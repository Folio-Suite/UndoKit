// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

// A single batch identity prevents splicing members from different proposals.
// Only the immutable encoded representation is sent to the transaction coordinator.
final class HistoryPreparedGroup: Sendable {
    let token: HistoryToken
    let registrationID: UUID
    let effects: [HistoryEffect]

    init(token: HistoryToken, registrationID: UUID, effects: [HistoryEffect]) {
        self.token = token
        self.registrationID = registrationID
        self.effects = effects
    }
}

extension HistoryOperationContext {
    func prepare<Handler: HistoryTypedOperationHandler>(
        _ effects: [HistoryTypedEffect<Handler.Effect>], for handler: Handler
    ) throws -> HistoryPreparedEffects<Handler.Effect> {
        guard let definition = registration as? HistorySessionOperationDefinition<Handler>,
              definition.handler === handler, let effectByteLimit else {
            throw HistoryFailure(.identityConflict, stage: .delivery, disposition: .usable)
        }
        guard effects.map(\.memberID) == memberIDs else {
            throw HistoryFailure(.invalidInput, stage: .delivery, disposition: .usable)
        }
        var budget = HistoryEffectBudget(limit: effectByteLimit)
        let encoded = try effects.map { effect in
            let member = try definition.encodeEffect(effect)
            try budget.include(member)
            return member
        }
        let group = HistoryPreparedGroup(token: token, registrationID: definition.identity, effects: encoded)
        var prepared = effects
        for index in prepared.indices { prepared[index].prepared = group }
        return HistoryPreparedEffects(
            undoBytes: budget.undoBytes, redoBytes: budget.redoBytes,
            outcome: .accepted(prepared))
    }
}

extension HistorySessionOperationDefinition {
    func encodeEffect(_ effect: HistoryTypedEffect<Handler.Effect>) throws -> HistoryEffect {
        func payload(_ value: Handler.Effect) throws -> HistoryPayload {
            HistoryPayload(family: operation, version: effectVersion,
                           data: try encodeEnvelope(value, using: effectCodec))
        }
        return try HistoryEffect(memberID: effect.memberID, undo: payload(effect.undo),
                                 redo: payload(effect.redo), resources: effect.resources)
    }

    func outcome(_ value: HistoryTypedOutcome<Handler.Effect>, token: HistoryToken,
                 members: [UUID]? = nil) -> HistoryHostOutcome {
        switch value {
        case .rejected: return .rejected
        case .unresolved: return .unresolved
        case .accepted(let effects):
            // An invalid result after a possible commit can only be resolved by receipt lookup.
            let ids = effects.map(\.memberID)
            guard members == nil || members == ids else { return .unresolved }
            if let group = effects.first?.prepared {
                // Lookup can follow a reopen with a newly created compatible registration.
                // A live callback must return its own proposal for this exact token.
                if group.registrationID != identity {
                    guard members == nil, group.effects.allSatisfy({
                        acceptsEffect($0.undo) && acceptsEffect($0.redo)
                    }) else { return .unresolved }
                }
                guard group.token == token,
                      group.effects.map(\.memberID) == ids,
                      effects.allSatisfy({ $0.prepared === group }) else { return .unresolved }
                return .accepted(group.effects)
            }
            guard effects.allSatisfy({ $0.prepared == nil }) else { return .unresolved }
            do { return .accepted(try effects.map(encodeEffect)) } catch { return .unresolved }
        }
    }
}

struct HistoryRegisteredMember: Sendable {
    let material: HistoryRecoveryMaterial
    let host: any HistoryHost

    func decode<Handler: HistoryTypedOperationHandler>(
        for handler: Handler, using definition: HistorySessionOperationDefinition<Handler>?
    ) throws -> HistoryRecoveryEffect<Handler.Effect> {
        guard let definition, definition.handler === handler else {
            throw HistoryFailure(.identityConflict, stage: .reconciliation, disposition: .usable)
        }
        do {
            return try HistoryRecoveryEffect(memberID: material.memberID, ordinal: material.ordinal,
                                             effect: definition.decodeEffect(material.payload))
        } catch {
            throw HistoryFailure(.compatibility, stage: .reconciliation, disposition: .usable)
        }
    }
}

extension HistorySessionAdvanced {
    // Resolve the exact session registration in the same main-actor turn as
    // the protected read. Only immutable wire material crosses to the actor.
    func registeredMember(_ plan: HistoryRecoveryPlan, groupID: UUID, ordinal: Int) throws -> HistoryRegisteredMember {
        let material = try recoveryMaterial(plan, groupID: groupID, ordinal: ordinal)
        guard let operation = session?.operations[material.payload.family] else {
            throw HistoryFailure(.compatibility, stage: .reconciliation, disposition: .usable)
        }
        return HistoryRegisteredMember(material: material, host: operation.host)
    }
}
