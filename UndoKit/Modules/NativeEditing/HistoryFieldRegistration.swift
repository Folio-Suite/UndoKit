// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistoryNativeCoordinator {
    func register(_ field: HistoryField<String>) async throws -> String {
        let prepared = try await prepareFields([field], on: nil)
        publishFields(prepared)
        refreshAvailability()
        return prepared.values[0]
    }

    struct PreparedFields {
        let values: [String]
        fileprivate let pending: [String: HistoryNativeFieldState]
    }

    // An unavailable or losing presentation must never grant close-time journal
    // access. Stage the whole batch, including repeated declarations of one field.
    func prepareFields(_ declarations: [HistoryField<String>], on attachment: HistoryAttachment?) async throws
        -> PreparedFields {
        guard let configuration = session.configuration, let generation = session.engine?.snapshot.generation else {
            throw failure(.missingHistory)
        }
        let epoch = session.epoch
        var snapshots: [String: HistoryFieldSnapshot<String>] = [:]
        for field in declarations {
            guard field.session === session, !field.id.isEmpty, field.id.utf8.count <= 100, !field.mappingID.isEmpty,
                field.mappingID.utf8.count <= 256, field.version > 0
            else { throw failure(.invalidInput) }
            if fields[field.id] == nil, snapshots[field.id] == nil {
                snapshots[field.id] = try await field.read()
                try attachment?.requireAvailable()
                guard session.epoch == epoch, session.engine?.snapshot.generation == generation,
                    session.status.phase != .closing, session.status.phase != .closed
                else { throw failure(.identityConflict) }
            }
        }
        let directory = journalDirectory(configuration)
        var pending: [String: HistoryNativeFieldState] = [:]
        let values = try declarations.map { field in
            if let existing = fields[field.id] ?? pending[field.id] {
                guard existing.matches(field) else { throw failure(.identityConflict) }
                return existing.requiresDecision && transaction == nil ? existing.proposed : existing.base.value
            }
            guard let snapshot = snapshots[field.id] else { throw failure(.identityConflict) }
            let name = field.id.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
            let state = HistoryNativeFieldState(
                field, snapshot: snapshot, journalURL: directory.appendingPathComponent(name))
            do {
                try state.restore(configuration: configuration, generation: generation)
                if state.requiresDecision { unboundJournals.insert(field.id) }
            } catch {
                unboundJournals.insert(field.id)
                block(error)
                throw error
            }
            pending[field.id] = state
            return state.proposed
        }
        return PreparedFields(values: values, pending: pending)
    }

    func install(
        _ adapter: any HistoryNativePlatformAdapter, on attachment: HistoryAttachment, fields: PreparedFields
    ) throws {
        // Checkpoint observers can request an edit or disconnect synchronously.
        // Keep admission closed until the last throwing check has passed.
        refreshAvailability()
        try attachment.requireAvailable()
        register(adapter)
        publishFields(fields)
    }

    private func publishFields(_ prepared: PreparedFields) {
        for (id, state) in prepared.pending {
            fields[id] = state
            unboundJournals.remove(id)
        }
    }
}
