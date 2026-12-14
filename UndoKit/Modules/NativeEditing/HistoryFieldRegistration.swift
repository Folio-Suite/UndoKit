// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
internal import UndoKitDraftJournals

extension HistoryNativeCoordinator {
    struct PreparedFields {
        let values: [String]
        fileprivate let pending: [String: HistoryNativeFieldState]
    }

    func register(_ field: HistoryField<String>) async throws -> String {
        let prepared = try await prepareFields([field], on: nil)
        publishFields(prepared)
        refreshAvailability()
        return prepared.values[0]
    }

    // Read every new field before publishing any handles. A later read can suspend
    // while the whole presentation disconnects or another presentation wins a binding.
    func prepareFields(
        _ declarations: [HistoryField<String>], on attachment: HistoryAttachment?
    ) async throws -> PreparedFields {
        if let journalOpeningFailure { throw journalOpeningFailure }
        guard let generation = session.engine?.snapshot.generation else { throw failure(.missingHistory) }
        let epoch = session.epoch
        var snapshots: [String: HistoryFieldSnapshot<String>] = [:]
        for field in declarations {
            guard field.session === session, !field.id.isEmpty, field.id.utf8.count <= 100,
                  !field.mappingID.isEmpty, field.mappingID.utf8.count <= 256,
                  !field.codec.identifier.isEmpty, field.version > 0 else { throw failure(.invalidInput) }
            if fields[field.id] == nil, snapshots[field.id] == nil {
                snapshots[field.id] = try await field.read()
                try attachment?.requireCurrent()
                guard session.epoch == epoch, session.engine?.snapshot.generation == generation,
                      !session.closeRequested, !session.closed else { throw failure(.identityConflict) }
            }
        }
        try attachment?.requireCurrent()
        var pending: [String: HistoryNativeFieldState] = [:]
        let values = try declarations.map { field in
            if let existing = fields[field.id] ?? pending[field.id] {
                guard existing.matches(field) else { throw failure(.identityConflict) }
                return existing.requiresDecision && transaction == nil ? existing.proposed : existing.base.value
            }
            guard let snapshot = snapshots[field.id] else { throw failure(.identityConflict) }
            let state = try bind(field, snapshot: snapshot)
            pending[field.id] = state
            return state.proposed
        }
        try attachment?.requireCurrent()
        return PreparedFields(values: values, pending: pending)
    }

    // Installing native routing posts synchronous notifications. Keep new handles
    // private until that step and the attachment's last lifetime check succeed.
    func publishFields(_ prepared: PreparedFields) {
        for (id, state) in prepared.pending {
            fields[id] = state
            unboundJournals.remove(id)
        }
    }

    private func bind(_ field: HistoryField<String>, snapshot: HistoryFieldSnapshot<String>) throws
        -> HistoryNativeFieldState {
        guard let journalDirectory, let limits = session.configuration?.limits else { throw failure(.missingHistory) }
        do {
            let state = try HistoryNativeFieldState(
                field, snapshot: snapshot, directory: journalDirectory, limits: limits)
            // Evidence discovered since opening must remain gated if a sibling fails to bind.
            if state.requiresDecision { unboundJournals.insert(field.id) }
            return state
        } catch {
            let failure: Error = (error as? DraftJournalEntryError)?.historyFailure(stage: .preparation) ?? error
            unboundJournals.insert(field.id)
            block(failure)
            throw failure
        }
    }
}
