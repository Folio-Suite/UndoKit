// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

struct HistorySessionOperationDefinition<Handler: HistoryTypedOperationHandler>: Sendable {
    // This identity binds a handle to the original registration instance.
    // The stable family name separately identifies its persisted payloads.
    let identity = UUID()
    let operation: String
    let commandVersion: Int
    let effectVersion: Int
    let commandCodec: HistoryCodec<Handler.Command>
    let effectCodec: HistoryCodec<Handler.Effect>
    let handler: Handler
    let fingerprint: @Sendable ([Handler.Command]) throws -> Data
    let metadata: @Sendable ([Handler.Command]) throws -> HistoryOperationMetadata

    init(
        operation: String, commandVersion: Int, effectVersion: Int,
        commandCodec: HistoryCodec<Handler.Command>, effectCodec: HistoryCodec<Handler.Effect>,
        handler: Handler, fingerprint: @escaping @Sendable ([Handler.Command]) throws -> Data,
        metadata: @escaping @Sendable ([Handler.Command]) throws -> HistoryOperationMetadata = { _ in
            HistoryOperationMetadata()
        }
    ) throws {
        try HistoryRegistrationValidation.validate(operation: operation)
        try HistoryRegistrationValidation.validate(commandCodec, version: commandVersion)
        try HistoryRegistrationValidation.validate(effectCodec, version: effectVersion)
        self.operation = operation
        self.commandVersion = commandVersion
        self.effectVersion = effectVersion
        self.commandCodec = commandCodec
        self.effectCodec = effectCodec
        self.handler = handler
        self.fingerprint = fingerprint
        self.metadata = metadata
    }

    func encode(_ values: [Handler.Command], generation: UUID) throws -> HistoryCommand {
        // The fingerprint covers host intent for the ordered group as a whole.
        // Individual codec envelopes preserve the members' representations.
        let metadata = try metadata(values)
        return HistoryCommand(
            fingerprint: try fingerprint(values),
            members: try values.map {
                HistoryMember(
                    payload: HistoryPayload(
                        family: operation, version: commandVersion,
                        data: try encodeEnvelope($0, using: commandCodec)))
            }, restorationOrigin: metadata.restorationOrigin, presentation: metadata.presentation,
            expectedGeneration: generation)
    }

    func commands(_ members: [HistoryMember]) throws -> [(UUID, Handler.Command)] {
        try members.map {
            guard $0.payload.family == operation, $0.payload.version == commandVersion else { throw incompatible() }
            return ($0.id, try decodeEnvelope($0.payload.data, using: commandCodec, stage: .delivery))
        }
    }
    private func effectEnvelope(_ payload: HistoryPayload) throws -> HistoryCodecEnvelope {
        guard payload.family == operation, payload.version == effectVersion else { throw incompatible() }
        return try validatedEnvelope(payload.data, using: effectCodec, stage: .delivery)
    }

    func acceptsEffect(_ payload: HistoryPayload) -> Bool {
        // Availability preflight checks representation identity. Actual decoding
        // stays with the handler at delivery, where the typed values belong.
        (try? effectEnvelope(payload)) != nil
    }

    func effects(_ members: [HistoryMember]) throws -> [(UUID, Handler.Effect)] {
        try members.map { ($0.id, try effectCodec.decode(effectEnvelope($0.payload).bytes)) }
    }

    func outcome(_ value: HistoryTypedOutcome<Handler.Effect>, members: [UUID]? = nil) -> HistoryHostOutcome {
        switch value {
        case .rejected: return .rejected
        case .unresolved: return .unresolved
        case .accepted(let effects):
            // Acceptance may already be durable on the host. A member mismatch
            // or encoding failure leaves UndoKit without usable evidence until lookup.
            guard members == nil || members == effects.map(\.memberID) else { return .unresolved }
            do {
                return .accepted(
                    try effects.map {
                        HistoryEffect(
                            memberID: $0.memberID,
                            undo: HistoryPayload(
                                family: operation, version: effectVersion,
                                data: try encodeEnvelope($0.undo, using: effectCodec)),
                            redo: HistoryPayload(
                                family: operation, version: effectVersion,
                                data: try encodeEnvelope($0.redo, using: effectCodec)), resources: $0.resources)
                    })
            } catch { return .unresolved }
        }
    }
    private func incompatible() -> HistoryFailure {
        HistoryFailure(.compatibility, stage: .delivery, disposition: .usable)
    }
}

final class HistorySessionActorHost<Handler: HistoryOperationHandler>: HistoryHost {
    let definition: HistorySessionOperationDefinition<Handler>
    init(definition: HistorySessionOperationDefinition<Handler>) { self.definition = definition }
    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        await definition.handler.deliverSession(delivery, definition: definition)
    }
    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        await definition.handler.lookupSession(token, definition: definition)
    }
}

final class HistorySessionMainActorHost<Handler: MainActorHistoryOperationHandler>: HistoryHost {
    let definition: HistorySessionOperationDefinition<Handler>
    init(definition: HistorySessionOperationDefinition<Handler>) { self.definition = definition }
    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        await definition.handler.deliverSession(delivery, definition: definition)
    }
    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        await definition.handler.lookupSession(token, definition: definition)
    }
}

// Keep decoding, delivery and effect encoding inside each handler's isolation.
// Non-Sendable domain values stay behind these adapters.
extension HistoryOperationHandler {
    func encodeSessionCommands(
        _ values: [Command], definition: HistorySessionOperationDefinition<Self>,
        generation: UUID
    ) throws -> HistoryCommand {
        try definition.encode(values, generation: generation)
    }
    func deliverSession(
        _ delivery: HistoryDelivery,
        definition: HistorySessionOperationDefinition<Self>
    ) async -> HistoryHostOutcome {
        let value: HistoryTypedOutcome<Effect>
        // Decode the entire group before the first host effect is possible.
        // A decoding failure can therefore leave the scope usable.
        do {
            let context = HistoryOperationContext(token: delivery.token, restorationOrigin: delivery.restorationOrigin)
            switch delivery.kind {
            case .command: value = await apply(try definition.commands(delivery.members), context: context)
            case .undo: value = await undo(try definition.effects(delivery.members), context: context)
            case .redo: value = await redo(try definition.effects(delivery.members), context: context)
            }
        } catch { return .failure(HistoryFailure(.compatibility, stage: .delivery, disposition: .usable)) }
        return definition.outcome(value, members: delivery.members.map(\.id))
    }
    func lookupSession(
        _ token: HistoryToken,
        definition: HistorySessionOperationDefinition<Self>
    ) async -> HistoryHostOutcome {
        definition.outcome(await outcome(for: token))
    }
}

@MainActor extension MainActorHistoryOperationHandler {
    func encodeSessionCommands(
        _ values: [Command], definition: HistorySessionOperationDefinition<Self>,
        generation: UUID
    ) throws -> HistoryCommand {
        try definition.encode(values, generation: generation)
    }
    func deliverSession(
        _ delivery: HistoryDelivery,
        definition: HistorySessionOperationDefinition<Self>
    ) async -> HistoryHostOutcome {
        let value: HistoryTypedOutcome<Effect>
        do {
            let context = HistoryOperationContext(token: delivery.token, restorationOrigin: delivery.restorationOrigin)
            switch delivery.kind {
            case .command: value = await apply(try definition.commands(delivery.members), context: context)
            case .undo: value = await undo(try definition.effects(delivery.members), context: context)
            case .redo: value = await redo(try definition.effects(delivery.members), context: context)
            }
        } catch { return .failure(HistoryFailure(.compatibility, stage: .delivery, disposition: .usable)) }
        return definition.outcome(value, members: delivery.members.map(\.id))
    }
    func lookupSession(
        _ token: HistoryToken,
        definition: HistorySessionOperationDefinition<Self>
    ) async -> HistoryHostOutcome {
        definition.outcome(await outcome(for: token))
    }
}
