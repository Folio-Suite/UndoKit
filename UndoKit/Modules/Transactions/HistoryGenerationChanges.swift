// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    /// Explicitly omit this scope's retained history after the host has adopted
    /// coherent current state. All transactions must be settled. Other scopes,
    /// native Document Versions, backups, and host resources are untouched.
    /// - Parameters:
    ///   - baseline: Host-authored current state for the new generation.
    ///   - resources: Opaque objects required by that state.
    /// - Returns: New generation ID. Subsequent submissions, Undo and Redo must
    ///   bind to this generation before host delivery.
    /// - Throws: Admission, storage or capacity failure. No generation is
    ///   retired when admission fails.
    @discardableResult func clearHistory(
        adopting baseline: HistoryPayload, resources: [HistoryObjectReference] = [],
        protection: any HistoryRecoveryProtection
    ) throws -> UUID {
        try requireIdle()
        guard !protection.hasRecoveryPlans else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        return try retireGeneration(adopting: baseline, resources: resources, protection: protection)
    }

    /// Acknowledge lost continuity from an irrecoverable unresolved outcome.
    /// The entire failed store is first copied to the caller's absent quarantine
    /// URL; reset proceeds only after that copy succeeds. The host must establish
    /// current domain reality independently before calling this method.
    /// - Parameters:
    ///   - baseline: Host-confirmed coherent current state.
    ///   - resources: Opaque objects required by that state.
    ///   - destination: Absent URL for the failed store copy.
    /// - Returns: New generation ID requiring client reattachment.
    /// - Throws: Busy without unresolved evidence, failed quarantine copy,
    ///   invalid input, capacity or storage failure.
    @discardableResult func resetUnresolvedHistory(
        adopting baseline: HistoryPayload, resources: [HistoryObjectReference] = [],
        quarantineAt destination: URL, protection: any HistoryRecoveryProtection
    ) throws -> UUID {
        try activity.requireAdmission()
        guard !protection.hasRecoveryPlans, snapshot.isSuspended else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        let pending = try history.fetch(HistoryOperationRecord.self, predicate: NSPredicate(
            format: "\(#keyPath(HistoryOperationRecord.scopeKey)) == %@ AND " +
                "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
                "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
                "\(#keyPath(HistoryOperationRecord.stage)) != %@",
            scope.uuidString, "accepted", "rejected", "cancelled"))
        guard !pending.isEmpty else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        try store.copyIdle(to: destination, allowingUnresolved: true)
        return try retireGeneration(adopting: baseline, resources: resources, protection: protection)
    }

    private func retireGeneration(adopting baseline: HistoryPayload,
                                  resources: [HistoryObjectReference],
                                  protection: any HistoryRecoveryProtection) throws -> UUID {
        guard history.valid(baseline), history.valid(resources), history.hasCapacity(bytes: baseline.data.count) else {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        let generation = UUID()
        do {
            try deleteRetiredHistory()
            let row = try history.scopeRecord()
            row.positionTracked = row.recordingEnabled
            row.undoHeadKey = nil
            row.redoHeadKey = nil
            row.redoDepth = 0
            row.generationID = generation.uuidString
            row.nextSequence = Int64(2)
            row.latestAcceptedSequence = Int64(0)
            row.currentBaselineSequence = Int64(1)
            row.undoFloorSequence = row.recordingEnabled ? row.nextSequence : row.currentBaselineSequence
            row.requiresGenerationBinding = true
            row.offStartSequence = row.recordingEnabled ? 0 : row.nextSequence
            row.suspended = false
            row.committedVersion += 1
            let checkpointID = UUID()
            let checkpoint = history.insert(HistoryCheckpointRecord.self)
            checkpoint.key = checkpointID.uuidString
            checkpoint.scopeKey = scope.uuidString
            checkpoint.name = nil
            checkpoint.sequence = Int64(1)
            checkpoint.latestAcceptedSequence = Int64(0)
            checkpoint.recordedAt = Date()
            checkpoint.family = Data(baseline.family.utf8)
            checkpoint.version = Int64(baseline.version)
            checkpoint.state = baseline.data
            checkpoint.stateDigest = history.digest(baseline)
            try history.addResourceReferences(resources, ownerType: "checkpoint",
                                      ownerKey: history.transactionKey(checkpointID))
            try history.saveContext()
            sessionStartSequence = row.nextSequence
            positionPolicy.retiredGeneration()
            protection.invalidateRecoveryPlans()
            updateSnapshot()
            return generation
        } catch {
            context.rollback()
            throw error
        }
    }

    private func deleteRetiredHistory() throws {
        try deleteScopedRecords(HistoryOperationRecord.self, scopePath: \.scopeKey)
        try deleteScopedRecords(HistoryCheckpointRecord.self, scopePath: \.scopeKey)
        try deleteScopedRecords(HistoryGapRecord.self, scopePath: \.scopeKey)
        try deleteScopedRecords(HistoryHoldRecord.self, scopePath: \.scopeKey)
        try deleteScopedRecords(HistoryRetiredCommandRecord.self, scopePath: \.scopeKey)
        let references = try history.fetch(HistoryResourceRecord.self, predicate: NSPredicate(
            format: "\(#keyPath(HistoryResourceRecord.ownerKey)) BEGINSWITH %@", scope.uuidString + ":"))
        try history.removeResourceReferences(references)
    }

    private func deleteScopedRecords<Record: HistoryManagedRecord>(
        _ type: Record.Type, scopePath: KeyPath<Record, String?>
    ) throws {
        let field = NSExpression(forKeyPath: scopePath).keyPath
        for row in try history.fetch(type, predicate: NSPredicate(
            format: "%K == %@", field, scope.uuidString
        )) {
            context.delete(row)
        }
    }
}
