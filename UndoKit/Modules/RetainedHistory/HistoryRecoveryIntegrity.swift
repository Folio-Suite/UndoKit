// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension RetainedHistory {
    func recoveryAcceptedSequence(_ source: HistoryRecoverySource) throws -> Int64 {
        switch source {
        case .current:
            return try history.scopeRecord().latestAcceptedSequence
        case .checkpoint(let id):
            let request = HistoryCheckpointRecord.fetchRequest()
            request.predicate = NSPredicate(format: "\(#keyPath(HistoryCheckpointRecord.scopeKey)) == %@ AND " +
                "\(#keyPath(HistoryCheckpointRecord.key)) == %@", scope.uuidString, id.uuidString)
            request.fetchLimit = 1
            guard let row = try context.fetch(request).first else {
                throw HistoryFailure(.missingHistory, stage: .admission, disposition: .usable)
            }
            return row.latestAcceptedSequence
        }
    }

    /// Validate the persisted transition chain rather than assuming every sequence
    /// is an accepted group: checkpoints and rejected requests legitimately consume numbers.
    func validateRecoveryChain(_ plan: HistoryRecoveryPlan, rows: [HistoryOperationRecord],
                               after cursor: Int64?, exhausted: Bool) throws {
        let forward = plan.direction == .forward
        var expected = plan.baselineAcceptedSequence
        if let cursor {
            let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
                NSPredicate(format: "%K == %@", #keyPath(HistoryOperationRecord.sequence), NSNumber(value: cursor)))
            request.fetchLimit = 1
            guard let row = try context.fetch(request).first else { throw brokenRecoveryChain() }
            // A forward page must link back to the cursor. A reverse page must start at the
            // predecessor named by the cursor row, even across sequence holes.
            expected = forward ? cursor : row.previousAcceptedSequence
        }
        for row in rows {
            let sequence = row.sequence
            let previous = row.previousAcceptedSequence
            guard previous >= 0, previous < sequence,
                  (forward ? previous : sequence) == expected else { throw brokenRecoveryChain() }
            expected = forward ? sequence : previous
        }
        guard !exhausted || expected == plan.targetAcceptedSequence else { throw brokenRecoveryChain() }
    }

    private func brokenRecoveryChain() -> HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .usable,
                       underlyingDescription: "A required accepted transition is missing or inconsistent")
    }
}
