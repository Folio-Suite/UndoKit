// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

internal import UndoKitDraftJournals

// A session may contain unrelated field types. Keep each value with the declaration
// that can compare, encode and prepare it. Only lifecycle operations cross this seam.
@MainActor protocol NativeDraft: AnyObject {
    var hasChanges: Bool { get }
    var composing: Bool { get set }
    var lastPublishedToken: HistoryToken? { get set }
    var prepared: HistoryCommand? { get set }
    var rejected: Bool { get set }
    var liveRejectionEditable: Bool { get set }
    var requiresExplicitDecision: Bool { get }
    var requiresDecision: Bool { get set }
    func capture(from transaction: HistoryNativeCoordinator.Transaction) throws -> Bool
    func verifyBase() async throws
    func prepare(generation: UUID) async throws -> HistoryCommand?
    func refresh(in coordinator: HistoryNativeCoordinator) async throws
    func persist() throws
    func retire()
}

@MainActor final class HistoryNativeFieldState<Value: Equatable & Sendable>: NativeDraft {
    let declaration: HistoryField<Value>
    private let journal: DraftJournalField
    var base: HistoryFieldSnapshot<Value>
    var proposed: Value
    var hasChanges: Bool { proposed != base.value }
    var composing = false
    // In-memory only. Record success after the authoritative read and render.
    var lastPublishedToken: HistoryToken?
    var prepared: HistoryCommand?
    var rejected = false
    // A restored rejection has durable evidence but no current native callback history.
    var liveRejectionEditable = false
    var requiresExplicitDecision: Bool { requiresDecision && !liveRejectionEditable }
    var requiresDecision = false

    init(
        _ field: HistoryField<Value>, snapshot: HistoryFieldSnapshot<Value>,
        directory: DraftJournalDirectory, limits: HistoryLimits
    ) throws {
        let mapping = DraftFieldMapping(
            field: field.id, mapping: field.mappingID, codec: field.codec.identifier,
            configuration: field.codec.configuration, version: field.version)
        let binding = try directory.bind(
            mapping, maxPayloadBytes: limits.maxPayloadBytes, maxMembers: limits.maxMembers,
            decode: { try field.codec.decode($0) })
        declaration = field
        journal = binding.handle
        if let restored = binding.restored {
            base = HistoryFieldSnapshot(value: restored.base, revision: restored.journal.revision)
            proposed = restored.proposed
            composing = restored.journal.composing
            prepared = restored.journal.prepared?.value
            rejected = restored.journal.rejected
            // The original native callbacks belonged to the previous presentation.
            requiresDecision = true
        } else {
            base = snapshot
            proposed = snapshot.value
        }
    }
    func matches(_ other: HistoryField<Value>) -> Bool {
        declaration.id.utf8.elementsEqual(other.id.utf8) && declaration.mappingID == other.mappingID
            && declaration.operationIdentity == other.operationIdentity
            && declaration.version == other.version && declaration.codec.identifier == other.codec.identifier
            && declaration.codec.configuration == other.codec.configuration && declaration.session === other.session
    }
    func capture(from transaction: HistoryNativeCoordinator.Transaction) throws -> Bool {
        guard let adapter = transaction.adapter as? any HistoryNativePlatformAdapter<Value> else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .suspended)
        }
        guard let current = adapter.capture(control: transaction.control) else { return false }
        if prepared != nil, !rejected, current.value != proposed {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .suspended)
        }
        proposed = current.value
        composing = current.composing
        return true
    }

    func verifyBase() async throws {
        guard try await declaration.read() == base else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .suspended)
        }
    }

    func prepare(generation: UUID) async throws -> HistoryCommand? {
        try await declaration.prepare(base, proposed, generation)
    }

    func refresh(in coordinator: HistoryNativeCoordinator) async throws {
        // Preserve the journal until both the authoritative read and removal succeed.
        let authoritative = try await declaration.read()
        try removeJournal()
        base = authoritative
        proposed = authoritative.value
        prepared = nil
        rejected = false
        liveRejectionEditable = false
        composing = false
        requiresDecision = false
        coordinator.render(field: declaration.id, value: authoritative.value)
    }

    func persist() throws {
        // Live Redo can survive a return to the baseline without a recovery obligation.
        if !hasChanges && !composing && prepared == nil && !requiresDecision {
            try removeJournal()
            return
        }
        try journalMutation {
            try journal.capture(DraftCapture(
                base: declaration.codec.encode(base.value), revision: base.revision,
                proposed: declaration.codec.encode(proposed), composing: composing,
                prepared: prepared.map(HistoryPreparedEvidence.Command.init), rejected: rejected))
        }
    }
    func removeJournal() throws {
        try journalMutation { try journal.remove() }
    }
    func retire() { journal.retire() }

    private func journalMutation(_ mutation: () throws -> Void) throws {
        do { try mutation() } catch let error as DraftJournalEntryError {
            throw error.historyFailure(stage: .preparation)
        }
    }
}

extension DraftJournalEntryError {
    @MainActor func historyFailure(stage: HistoryFailureStage) -> HistoryFailure {
        switch self {
        case .capacity: HistoryFailure(.capacity, stage: stage, disposition: .suspended)
        case .compatibility: HistoryFailure(.compatibility, stage: stage, disposition: .suspended)
        case .unreadable(let underlying): HistorySession.describe(underlying, stage: .preparation)
        }
    }
}
