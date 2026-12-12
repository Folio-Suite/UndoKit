// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// One registered operation, bound to its actual host adapter rather than a Swift type name.
public struct AnyHistoryOperation: Sendable {
    /// Stable family name used to route stored Commands and effects.
    public let operation: String
    let identity: UUID
    let host: any HistoryHost
    let acceptsEffect: @Sendable (HistoryPayload) -> Bool
}

/// Define the family, codecs, canonical intent and handler once during session setup.
/// Checkpoint support is independent of this declaration.
public struct HistoryOperation<Command: Sendable>: Sendable {
    /// Type-erased declaration to include in ``HistorySessionSetup/operations``.
    public let erased: AnyHistoryOperation
    let capture: @Sendable (Command) throws -> Command
    let encodeValues: @Sendable ([Command], UUID) async throws -> HistoryCommand

    /// Declares a family of transferable Commands for an actor-owned handler.
    ///
    /// `operation` is the stable family name. Use positive schema versions and
    /// stable codec identities and settings for the stored Commands and effects.
    /// UndoKit runs the codecs, fingerprint and metadata on `handler`'s actor.
    /// The fingerprint must describe the canonical intent of the entire ordered
    /// group and contain 1 to 4,096 bytes.
    ///
    /// `capture` runs synchronously on the main actor at submission. Copy mutable
    /// reference content there so encoding sees the submitted intent.
    /// - Throws: An invalid-input failure for an empty family name or codec
    ///   identifier, or a nonpositive schema version.
    public init<Handler: HistoryOperationHandler>(
        operation: String, commandVersion: Int = 1, effectVersion: Int = 1,
        commandCodec: HistoryCodec<Command>, effectCodec: HistoryCodec<Handler.Effect>,
        handler: Handler, fingerprint: @escaping @Sendable ([Command]) throws -> Data,
        metadata: @escaping @Sendable ([Command]) throws -> HistoryOperationMetadata = { _ in HistoryOperationMetadata()
        },
        capture: @escaping @Sendable (Command) throws -> Command = { $0 }
    ) throws where Handler.Command == Command {
        let definition = try HistorySessionOperationDefinition(
            operation: operation,
            commandVersion: commandVersion, effectVersion: effectVersion,
            commandCodec: commandCodec, effectCodec: effectCodec, handler: handler,
            fingerprint: fingerprint, metadata: metadata)
        erased = AnyHistoryOperation(
            operation: operation, identity: definition.identity,
            host: HistorySessionActorHost(definition: definition), acceptsEffect: definition.acceptsEffect)
        self.capture = capture
        encodeValues = { values, generation in
            try await handler.encodeSessionCommands(values, definition: definition, generation: generation)
        }
    }

    /// Declares a family of transferable Commands for a main-actor handler.
    ///
    /// Supply a stable family name, positive schema versions and stable codec
    /// identities and settings. UndoKit runs capture, fingerprint, metadata and
    /// codecs on the main actor. Supply 1 to 4,096 bytes for the fingerprint
    /// of the entire ordered group's canonical intent.
    ///
    /// Capture runs before encoding can suspend. Copy mutable reference content
    /// in `capture` so encoding sees the submitted intent.
    /// - Throws: An invalid-input failure for an empty family name or codec
    ///   identifier, or a nonpositive schema version.
    public init<Handler: MainActorHistoryOperationHandler>(
        operation: String, commandVersion: Int = 1, effectVersion: Int = 1,
        commandCodec: HistoryCodec<Command>, effectCodec: HistoryCodec<Handler.Effect>,
        handler: Handler, fingerprint: @escaping @Sendable ([Command]) throws -> Data,
        metadata: @escaping @Sendable ([Command]) throws -> HistoryOperationMetadata = { _ in HistoryOperationMetadata()
        },
        capture: @escaping @Sendable (Command) throws -> Command = { $0 }
    ) throws where Handler.Command == Command {
        let definition = try HistorySessionOperationDefinition(
            operation: operation,
            commandVersion: commandVersion, effectVersion: effectVersion,
            commandCodec: commandCodec, effectCodec: effectCodec, handler: handler,
            fingerprint: fingerprint, metadata: metadata)
        erased = AnyHistoryOperation(
            operation: operation, identity: definition.identity,
            host: HistorySessionMainActorHost(definition: definition), acceptsEffect: definition.acceptsEffect)
        self.capture = capture
        encodeValues = { values, generation in
            try await handler.encodeSessionCommands(values, definition: definition, generation: generation)
        }
    }
}
