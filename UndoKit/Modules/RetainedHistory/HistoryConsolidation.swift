// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension RetainedHistory {
    func consolidateHistory(through checkpointID: UUID,
                            policy: HistoryRetentionPolicy) throws -> HistoryConsolidationResult {
        try activity.requireIdle()
        guard policy.targetDetailedGroups >= 0,
              let boundary = try checkpoint(id: checkpointID) else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        try checkKeptCheckpoints(policy.keptCheckpointIDs)
        guard !Task.isCancelled else {
            throw HistoryFailure(.cancelled, stage: .admission, disposition: .usable)
        }
        let groupRequest = HistoryOperationRecord.retainedGroups(in: scope)
        groupRequest.fetchBatchSize = 256
        groupRequest.sortDescriptors = [
            NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: false),
        ]
        let groups = try context.fetch(groupRequest)
        let protected = try protectedGroupKeys(groups: groups,
            targetDetailedGroups: policy.targetDetailedGroups)
        let candidates = groups.filter {
            $0.sequence < boundary.info.sequence &&
            !protected.contains($0.commandID ?? "")
        }
        let keptCheckpoints = try protectedCheckpointIDs(including: checkpointID, policy: policy)
        let checkpoints = try history.records.fetch(HistoryCheckpointRecord.self, predicate: NSPredicate(
            format: "\(#keyPath(HistoryCheckpointRecord.scopeKey)) == %@ AND " +
                "\(#keyPath(HistoryCheckpointRecord.sequence)) < %@", scope.uuidString,
            NSNumber(value: boundary.info.sequence)))
        let removableCheckpoints = checkpoints.filter {
            guard let id = $0.key.flatMap(UUID.init(uuidString:)) else { return false }
            return !keptCheckpoints.contains(id)
        }
        // Groups and checkpoints share one deletion budget. A pass can exhaust all eligible
        // rows and still miss the requested depth because protected material must survive.
        let selectedGroups = Array(candidates.prefix(limits.maxReadPage))
        let remaining = max(0, limits.maxReadPage - selectedGroups.count)
        let selectedCheckpoints = Array(removableCheckpoints.prefix(remaining))
        try removeConsolidated(groups: selectedGroups, checkpoints: selectedCheckpoints)
        let retained = groups.count - selectedGroups.count
        return HistoryConsolidationResult(removedGroups: selectedGroups.count,
            removedCheckpoints: selectedCheckpoints.count,
            protectedGroups: protected.count, retainedGroups: retained,
            targetUnmet: retained > policy.targetDetailedGroups,
            hasMore: candidates.count > selectedGroups.count ||
                removableCheckpoints.count > selectedCheckpoints.count)
    }

    private func protectedCheckpointIDs(including checkpointID: UUID,
                                        policy: HistoryRetentionPolicy) throws -> Set<UUID> {
        let holds = try retentionHolds()
        var keptCheckpoints = policy.keptCheckpointIDs
        keptCheckpoints.insert(checkpointID)
        for hold in holds {
            if case .state(let id) = hold.kind { keptCheckpoints.insert(id) }
        }
        for plan in activeRecoveryPlans {
            if case .checkpoint(let id) = plan.source { keptCheckpoints.insert(id) }
            if case .checkpoint(let id) = plan.target { keptCheckpoints.insert(id) }
        }
        return keptCheckpoints
    }

    private func removeConsolidated(groups selectedGroups: [HistoryOperationRecord],
                                    checkpoints selectedCheckpoints: [HistoryCheckpointRecord]) throws {
        do {
            if !selectedGroups.isEmpty {
                let actions = try history.records.fetch(HistoryActionRecord.self, predicate: NSPredicate(
                    format: "%K IN %@", #keyPath(HistoryActionRecord.group), selectedGroups))
                try history.removeResourceReferences(ownerType: "action", ownerKeys: try actions.map { action in
                    guard let key = action.key else {
                        throw HistoryFailure(.storage, stage: .finalization, disposition: .suspended)
                    }
                    return key
                })
            }
            for group in selectedGroups {
                if Task.isCancelled {
                    throw HistoryFailure(.cancelled, stage: .admission, disposition: .usable)
                }
                _ = try history.stageRetirement(of: group, for: .pruning)
            }
            let keys = try selectedCheckpoints.map { history.records.transactionKey(try $0.uuid($0.key)) }
            try history.removeResourceReferences(ownerType: "checkpoint", ownerKeys: keys)
            for row in selectedCheckpoints { context.delete(row) }
            if !selectedGroups.isEmpty || !selectedCheckpoints.isEmpty {
                let scopeRow = try history.scopeRecord()
                // A surviving group can point to a pruned predecessor. Switch to the
                // surviving rows for traversal in the same commit as the deletion.
                if !selectedGroups.isEmpty { scopeRow.positionTracked = false }
                scopeRow.committedVersion += 1
                try history.saveRetention()
            }
        } catch {
            context.rollback()
            throw error
        }
    }

}
