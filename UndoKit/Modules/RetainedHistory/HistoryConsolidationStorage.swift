// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension RetainedHistory {
    func checkKeptCheckpoints(_ ids: Set<UUID>) throws {
        for id in ids where try checkpoint(id: id) == nil {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
    }

    func protectedGroupKeys(groups: [HistoryOperationRecord],
                            targetDetailedGroups: Int) throws -> Set<String> {
        var kept = Set(groups.prefix(targetDetailedGroups).compactMap { $0.commandID })
        // The latest accepted transition is the current structural endpoint
        // even when ordinary eligibility has changed independently.
        if let latest = groups.first?.commandID { kept.insert(latest) }
        kept.formUnion(groups.filter { $0.kind == "command" &&
            $0.state != "branched" }.prefix(limits.maxUndoGroups)
            .compactMap { $0.commandID })
        let holds = try retentionHolds()
        for hold in holds {
            if case .detail(let first, let last) = hold.kind {
                kept.formUnion(groups.filter { $0.sequence >= first &&
                    $0.sequence <= last }.compactMap { $0.commandID })
            }
        }
        for plan in activeRecoveryPlans {
            let lower = min(plan.baselineSequence, plan.targetSequence)
            let upper = max(plan.baselineSequence, plan.targetSequence)
            kept.formUnion(groups.filter { $0.sequence > lower &&
                $0.sequence <= upper }.compactMap { $0.commandID })
            // Reverse reconstruction omits the target effect from its steps.
            // Its historical endpoint still has to survive the live plan.
            if case .group(let id) = plan.target { kept.insert(id.uuidString) }
        }
        return includingStructuralPartners(of: kept, groups: groups)
    }

    private func includingStructuralPartners(of protected: Set<String>,
                                             groups: [HistoryOperationRecord]) -> Set<String> {
        var kept = protected
        // Keep structural partners of protected Undo/Redo actions, including
        // an original on a displaced branch and its compensation relation.
        var changed = true
        // A newly protected partner may have been visited earlier in this pass. Stop only
        // when another pass cannot enlarge the set.
        while changed {
            let before = kept.count
            for group in groups {
                let key = group.commandID ?? ""
                let source = group.targetGroupID
                let compensation = group.compensationGroupID
                if kept.contains(key) {
                    if let source { kept.insert(source) }
                    if let compensation { kept.insert(compensation) }
                } else if source.map(kept.contains) == true || compensation.map(kept.contains) == true {
                    kept.insert(key)
                }
            }
            changed = kept.count != before
        }
        return kept.intersection(Set(groups.compactMap { $0.commandID }))
    }

    // Keep just enough evidence to answer an exact retry and to reject reconstruction across
    // the missing effect. Dropping the receipt could execute an accepted Command twice.
    func retireAcceptedGroup(_ group: HistoryOperationRecord) throws {
        let groupID = try group.uuid(group.commandID)
        guard group.stage == "accepted" else {
            throw HistoryFailure(.storage, stage: .finalization, disposition: .suspended)
        }
        let retired = history.records.insert(HistoryRetiredCommandRecord.self)
        retired.key = history.records.transactionKey(groupID)
        retired.scopeKey = scope.uuidString
        retired.generationID = group.generationID
        retired.commandID = group.commandID
        retired.fingerprint = group.fingerprint
        retired.sequence = group.sequence
        retired.groupID = groupID.uuidString
        let gap = history.records.insert(HistoryGapRecord.self)
        gap.key = UUID().uuidString
        gap.scopeKey = scope.uuidString
        gap.generationID = group.generationID
        gap.lowerExclusiveSequence = group.sequence - 1
        gap.upperInclusiveSequence = group.sequence
        context.delete(group)
    }
}
