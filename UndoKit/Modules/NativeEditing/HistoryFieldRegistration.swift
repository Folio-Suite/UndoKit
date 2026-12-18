// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
internal import UndoKitDraftJournals

extension HistoryNativeCoordinator {
    struct PreparedFields<Value: Equatable & Sendable> {
        let values: [Value]
        fileprivate let pending: [String: HistoryNativeFieldState<Value>]
    }

    func register<Value>(_ field: HistoryField<Value>) async throws -> Value {
        let prepared = try await prepareFields([field], on: nil)
        publishFields(prepared)
        refreshAvailability()
        return prepared.values[0]
    }

    // Read every new field before publishing any handles. A later read can suspend
    // while the whole presentation disconnects or another presentation wins a binding.
    func prepareFields<Value>(
        _ declarations: [HistoryField<Value>], on attachment: HistoryAttachment?
    ) async throws -> PreparedFields<Value> {
        if let journalOpeningFailure { throw journalOpeningFailure }
        guard let generation = session.engine?.snapshot.generation else { throw failure(.missingHistory) }
        let epoch = session.epoch
        var snapshots: [String: HistoryFieldSnapshot<Value>] = [:]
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
        var pending: [String: HistoryNativeFieldState<Value>] = [:]
        let values = try declarations.map { field in
            if let bound = fields[field.id] ?? pending[field.id] {
                guard let existing = bound as? HistoryNativeFieldState<Value>, existing.matches(field) else {
                    throw failure(.identityConflict)
                }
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
    func publishFields<Value>(_ prepared: PreparedFields<Value>) {
        for (id, state) in prepared.pending {
            fields[id] = state
            unboundJournals.remove(id)
        }
    }

    private func bind<Value>(_ field: HistoryField<Value>, snapshot: HistoryFieldSnapshot<Value>) throws
        -> HistoryNativeFieldState<Value> {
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
