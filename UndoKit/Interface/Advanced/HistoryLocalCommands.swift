// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Actor-local operation setup for values that deliberately do not cross actors.
public struct HistoryLocalOperation<Handler: HistoryTypedOperationHandler>: Sendable {
    /// Type-erased declaration to include in ``HistorySessionSetup/operations``.
    public let erased: AnyHistoryOperation
    let definition: HistorySessionOperationDefinition<Handler>
}

extension HistoryLocalOperation where Handler: HistoryOperationHandler {
    /// Declares an operation for Commands and effects owned by a specific actor.
    ///
    /// Supply a stable family name, positive schema versions and stable codec
    /// identities and settings. UndoKit runs the codecs, fingerprint and optional
    /// group metadata on `handler`'s actor. Supply 1 to 4,096 bytes for the
    /// canonical intent fingerprint of the entire ordered group.
    /// - Throws: An invalid-input failure for an empty family name or codec
    ///   identifier, or a nonpositive schema version.
    public init(
        operation: String, commandVersion: Int = 1, effectVersion: Int = 1,
        commandCodec: HistoryCodec<Handler.Command>, effectCodec: HistoryCodec<Handler.Effect>,
        handler: Handler, fingerprint: @escaping @Sendable ([Handler.Command]) throws -> Data,
        metadata: @escaping @Sendable ([Handler.Command]) throws -> HistoryOperationMetadata = { _ in
            HistoryOperationMetadata()
        }
    ) throws {
        let definition = try HistorySessionOperationDefinition(
            operation: operation,
            commandVersion: commandVersion, effectVersion: effectVersion, commandCodec: commandCodec,
            effectCodec: effectCodec, handler: handler, fingerprint: fingerprint, metadata: metadata)
        self.definition = definition
        erased = AnyHistoryOperation(
            operation: operation, identity: definition.identity,
            host: HistorySessionActorHost(definition: definition), acceptsEffect: definition.acceptsEffect)
    }
}

extension HistoryLocalOperation where Handler: MainActorHistoryOperationHandler {
    /// Declares an operation for main-actor-owned Commands and effects.
    ///
    /// Supply a stable family name, positive schema versions and stable codec
    /// identities and settings. UndoKit runs the codecs, fingerprint and optional
    /// group metadata on the main actor. Supply 1 to 4,096 bytes for the canonical
    /// intent fingerprint of the entire ordered group.
    /// - Throws: An invalid-input failure for an empty family name or codec
    ///   identifier, or a nonpositive schema version.
    public init(
        operation: String, commandVersion: Int = 1, effectVersion: Int = 1,
        commandCodec: HistoryCodec<Handler.Command>, effectCodec: HistoryCodec<Handler.Effect>,
        handler: Handler, fingerprint: @escaping @Sendable ([Handler.Command]) throws -> Data,
        metadata: @escaping @Sendable ([Handler.Command]) throws -> HistoryOperationMetadata = { _ in
            HistoryOperationMetadata()
        }
    ) throws {
        let definition = try HistorySessionOperationDefinition(
            operation: operation,
            commandVersion: commandVersion, effectVersion: effectVersion, commandCodec: commandCodec,
            effectCodec: effectCodec, handler: handler, fingerprint: fingerprint, metadata: metadata)
        self.definition = definition
        erased = AnyHistoryOperation(
            operation: operation, identity: definition.identity,
            host: HistorySessionMainActorHost(definition: definition), acceptsEffect: definition.acceptsEffect)
    }
}

/// A session-bound handle for submitting Commands on the registered handler's actor.
///
/// Acquire it from ``HistorySession/localCommands(for:)`` and pass it to the
/// exact handler instance that declared the operation. Only encoded Commands
/// cross into the session's admission queue.
public struct HistoryLocalCommands<Handler: HistoryTypedOperationHandler>: Sendable {
    let session: HistorySession
    let operation: HistoryLocalOperation<Handler>
    let epoch: UUID
    let generation: UUID
}

extension HistoryOperationHandler {
    /// Encodes one Command synchronously on this handler's actor before asking the session to admit it.
    public func submit(
        _ command: Command, using commands: HistoryLocalCommands<Self>
    ) async -> HistorySubmissionResult {
        await submitGroup([command], using: commands)
    }
    /// Encodes an ordered group on the owning actor before submitting it for atomic delivery.
    ///
    /// This must be the exact handler that declared the operation. An identity
    /// mismatch or encoding error returns an unexecuted result.
    public func submitGroup(_ values: [Command], using commands: HistoryLocalCommands<Self>) async
        -> HistorySubmissionResult {
        guard commands.operation.definition.handler === self else {
            return .unexecuted(HistoryFailure(.identityConflict, stage: .admission, disposition: .usable))
        }
        do {
            let encoded = try commands.operation.definition.encode(values, generation: commands.generation)
            return await commands.session.submitEncoded(
                encoded, epoch: commands.epoch,
                generation: commands.generation, operation: commands.operation.erased)
        } catch {
            return .unexecuted(
                HistoryFailure(
                    .invalidInput, stage: .admission, disposition: .usable,
                    underlyingDescription: String(describing: error)))
        }
    }
}

@MainActor extension MainActorHistoryOperationHandler {
    /// Encodes one Command on the main actor before asking the session to admit it.
    public func submit(
        _ command: Command, using commands: HistoryLocalCommands<Self>
    ) async -> HistorySubmissionResult {
        await submitGroup([command], using: commands)
    }
    /// Encodes an ordered group synchronously on the main actor for atomic delivery.
    ///
    /// This must be the exact handler that declared the operation. An identity
    /// mismatch or encoding error returns an unexecuted result.
    public func submitGroup(_ values: [Command], using commands: HistoryLocalCommands<Self>) async
        -> HistorySubmissionResult {
        guard commands.operation.definition.handler === self else {
            return .unexecuted(HistoryFailure(.identityConflict, stage: .admission, disposition: .usable))
        }
        do {
            let encoded = try commands.operation.definition.encode(values, generation: commands.generation)
            return await commands.session.submitEncoded(
                encoded, epoch: commands.epoch,
                generation: commands.generation, operation: commands.operation.erased)
        } catch {
            return .unexecuted(
                HistoryFailure(
                    .invalidInput, stage: .admission, disposition: .usable,
                    underlyingDescription: String(describing: error)))
        }
    }
}

extension HistorySession {
    /// Acquires a handle for an actor-local operation registered in this session.
    ///
    /// Reacquire the handle after reopening the session or retiring its History
    /// Generation. Submit through the operation's registered handler.
    /// - Throws: A history failure if the session has no bound generation, the
    ///   declaration differs from the registration, or a session gate prevents access.
    public func localCommands<Handler>(for operation: HistoryLocalOperation<Handler>) throws -> HistoryLocalCommands<
        Handler
    > {
        guard let generation = engine?.snapshot.generation else { throw failure(.busy) }
        try requireHandle(epoch: epoch, generation: generation, operation: operation.erased)
        return HistoryLocalCommands(session: self, operation: operation, epoch: epoch, generation: generation)
    }
    func submitEncoded(
        _ command: HistoryCommand, epoch: UUID, generation: UUID,
        operation: AnyHistoryOperation
    ) async -> HistorySubmissionResult {
        do {
            // Actor-local values are already encoded. Check the handle again at
            // admission because its generation or session may have retired.
            try requireHandle(epoch: epoch, generation: generation, operation: operation)
            guard let engine else { throw failure(.missingHistory) }
            return HistorySubmissionResult(await engine.submit(command))
        } catch { return .unexecuted(Self.describe(error, stage: .admission)) }
    }
}
