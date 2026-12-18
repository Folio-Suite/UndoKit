// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// An authoritative field value paired with evidence of the host state it came from.
public struct HistoryFieldSnapshot<Value: Equatable & Sendable>: Equatable, Sendable {
    /// The value read from authoritative domain state. Supply an immutable snapshot
    /// with value semantics. Changes to an editor or model must never alter this value.
    public let value: Value
    /// Opaque host revision. Change it whenever a prior draft's editing base has become stale,
    /// even if the field value compares equal.
    public let revision: Data
    /// Pairs a value with the revision observed in the same authoritative read.
    public init(value: Value, revision: Data) {
        self.value = value
        self.revision = revision
    }
}

/// Declares one optional field draft and its mapping to an ordinary typed operation.
/// The host supplies immutable snapshots and defines semantic intent. UndoKit owns the journal.
/// Use value semantics for both the base and each proposal. Equality must include every
/// meaningful attribute, even when two values would display the same text.
@MainActor public struct HistoryField<Value: Equatable & Sendable> {
    /// Stable field identity within the scope, shared by all presentations of that field.
    /// Supply 1 to 100 UTF-8 bytes.
    public let id: String
    /// Stable identity of the field-to-Command mapping, using 1 to 256 UTF-8 bytes.
    /// Use a new identity for an incompatible change to that mapping.
    public let mappingID: String
    /// Representation of field values in the draft journal.
    public let codec: HistoryCodec<Value>
    /// Positive schema version for the field's journaled values.
    public let version: Int
    let operationIdentity: UUID
    let session: HistorySession
    let read: @MainActor () async throws -> HistoryFieldSnapshot<Value>
    let prepare: @MainActor (HistoryFieldSnapshot<Value>, Value, UUID) async throws -> HistoryCommand?

    /// Declares how a native draft becomes a group of semantic Commands.
    ///
    /// `commands` must belong to the session that owns this field. On the main
    /// actor, `read` supplies the current authoritative value and revision.
    /// Settlement checks both against the draft's base before invoking
    /// `makeCommands` with that base and the proposed value. Return an empty
    /// array when the proposal requires no host change. The operation handler
    /// still owns semantic validation when UndoKit delivers the resulting group.
    public init<Command: Sendable>(
        id: String, mappingID: String, codec: HistoryCodec<Value>, version: Int = 1,
        commands: HistoryCommands<Command>,
        read: @escaping @MainActor () async throws -> HistoryFieldSnapshot<Value>,
        makeCommands: @escaping @MainActor (HistoryFieldSnapshot<Value>, Value) throws -> [Command]
    ) {
        self.id = id
        self.mappingID = mappingID
        self.codec = codec
        self.version = version
        operationIdentity = commands.operation.erased.identity
        session = commands.session
        self.read = read
        prepare = { base, proposed, generation in
            let values = try makeCommands(base, proposed)
            guard !values.isEmpty else { return nil }
            return try await commands.encode(values, generation: generation)
        }
    }
}
