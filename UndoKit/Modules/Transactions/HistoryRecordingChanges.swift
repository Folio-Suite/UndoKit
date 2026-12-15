// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    /// Session-only inverse effects release their resource protection after a
    /// safe close or a settled reopening. Unresolved outcomes keep evidence.
    func releaseSessionReferences(save: Bool = true) throws {
        guard !snapshot.isSuspended else { return }
        let rows = try history.records.fetch(HistoryResourceRecord.self, predicate: NSPredicate(
            format: "\(#keyPath(HistoryResourceRecord.ownerType)) == %@ AND " +
                "\(#keyPath(HistoryResourceRecord.ownerKey)) BEGINSWITH %@", "session", scope.uuidString + ":"))
        try history.removeResourceReferences(rows)
        if save && context.hasChanges { try history.saveContext() }
    }

    /// Read the persisted mode; storage failures are returned to the host.
    func recordingMode() throws -> HistoryRecordingMode {
        try history.scopeRecord().recordingEnabled ? .on : .off
    }

    /// Change recording only at a settled boundary. Existing retained history
    /// and checkpoints remain available. The first accepted Off edit creates an
    /// Undo gap. Re-enabling requires a coherent host baseline and returns its
    /// checkpoint ID; Off returns nil. A failed transition leaves the mode intact.
    @discardableResult func setRecording(
        _ mode: HistoryRecordingMode, baseline: HistoryPayload? = nil,
        resources: [HistoryObjectReference] = [], protection: any HistoryRecoveryProtection
    ) throws -> UUID? {
        try requireIdle()
        guard !protection.hasRecoveryPlans else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        let row = try history.scopeRecord()
        let enabled = mode == .on
        guard row.recordingEnabled != enabled else { return nil }
        // Turning recording off alone leaves the previous position intact. Only an accepted
        // edit during that interval advances the floor and breaks the chain back to earlier
        // edits.
        let hadOffAction = row.offStartSequence > 0 &&
            row.undoFloorSequence >= row.offStartSequence
        var baselineID: UUID?
        if enabled {
            guard let baseline, history.valid(baseline), HistoryScopeStorage.valid(resources),
                  history.hasCapacity(bytes: baseline.data.count) else {
                throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
            }
            let id = UUID()
            let sequence = row.nextSequence
            let checkpoint = history.records.insert(HistoryCheckpointRecord.self)
            checkpoint.key = id.uuidString
            checkpoint.scopeKey = scope.uuidString
            checkpoint.name = nil
            checkpoint.sequence = sequence
            checkpoint.latestAcceptedSequence = row.latestAcceptedSequence
            checkpoint.recordedAt = Date()
            checkpoint.family = Data(baseline.family.utf8)
            checkpoint.version = Int64(baseline.version)
            checkpoint.state = baseline.data
            checkpoint.stateDigest = history.checkpointDigest(baseline)
            try history.addResourceReferences(resources, ownerType: "checkpoint",
                                              ownerKey: history.records.transactionKey(id))
            row.nextSequence = sequence + 1
            if hadOffAction { row.currentBaselineSequence = sequence }
            baselineID = id
        }
        if enabled {
            // Release transient references in the same save as the new checkpoint. A failed
            // transition must leave the previous protections in force.
            try releaseSessionReferences(save: false)
        }
        row.positionTracked = false
        positionPolicy.changeRecordingBoundary(
            enabled: enabled, hadOffAction: hadOffAction,
            nextSequence: row.nextSequence, scopeRow: row)
        row.committedVersion += 1
        try history.saveRetention()
        positionPolicy.commitRecordingBoundary(enabled: enabled)
        updateSnapshot()
        return baselineID
    }
}
