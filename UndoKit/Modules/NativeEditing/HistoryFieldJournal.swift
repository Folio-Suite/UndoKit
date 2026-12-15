// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

internal import UndoKitDraftJournals

@MainActor final class HistoryNativeFieldState {
    let declaration: HistoryField<String>
    private let journal: DraftJournalField
    var base: HistoryFieldSnapshot<String>
    var proposed: String
    var composing = false
    var prepared: HistoryCommand?
    var rejected = false
    // A restored rejection has durable evidence but no current native callback history.
    var liveRejectionEditable = false
    var requiresExplicitDecision: Bool { requiresDecision && !liveRejectionEditable }
    var requiresDecision = false

    init(
        _ field: HistoryField<String>, snapshot: HistoryFieldSnapshot<String>,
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
    func matches(_ other: HistoryField<String>) -> Bool {
        declaration.id.utf8.elementsEqual(other.id.utf8) && declaration.mappingID == other.mappingID
            && declaration.operationIdentity == other.operationIdentity
            && declaration.version == other.version && declaration.codec.identifier == other.codec.identifier
            && declaration.codec.configuration == other.codec.configuration && declaration.session === other.session
    }
    func persist() throws {
        // Live Redo can survive a return to the baseline without a recovery obligation.
        if proposed == base.value && !composing && prepared == nil && !requiresDecision {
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
