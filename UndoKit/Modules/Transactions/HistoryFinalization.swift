// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    func finish(commandID: UUID, outcome: HistoryHostOutcome, verifiedMemberIDs: [UUID]? = nil) async -> HistoryResult {
        do {
            guard let transaction = try history.records.operation(commandID: commandID.uuidString) else {
                throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
            }
            switch outcome {
            case .unresolved:
                transaction.stage = "unresolved"
                try history.saveContext()
                suspend()
                return .failure(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended))
            case .failure(let failure):
                guard failure.disposition == .usable else {
                    transaction.stage = "unresolved"
                    try history.saveContext()
                    suspend()
                    return .failure(failure)
                }
                return try closeUsableFailure(failure, transaction: transaction)
            case .rejected:
                transaction.stage = "rejectionPending"
                try history.saveContext()
                return try finalizeRejected(transaction)
            case .accepted(let effects):
                let memberIDs = try verifiedMemberIDs ?? history.preparedIDs(transaction)
                return try accept(effects, transaction: transaction, memberIDs: memberIDs)
            }
        } catch {
            context.rollback()
            suspend()
            return .failure(HistoryFailure(.storage, stage: .finalization,
                                           disposition: .suspended, underlyingDescription: String(describing: error)))
        }
    }

    private func accept(
        _ effects: [HistoryEffect], transaction: HistoryOperationRecord, memberIDs: [UUID]
    ) throws -> HistoryResult {
        // The host may already have committed. A malformed receipt must block publication of
        // the entire group. Each direction becomes a separate future Command, so all Undo
        // bytes must fit together and all Redo bytes must fit together.
        guard effects.map(\.memberID) == memberIDs,
              effects.allSatisfy({
                  history.valid($0.undo) && history.valid($0.redo) && history.valid($0.resources)
              }),
              effects.reduce(0, { $0 + $1.resources.count }) <= 10_000,
              effects.reduce(0, { total, effect in
                  total + effect.resources.reduce(0) { bytes, reference in
                      bytes + reference.objectKey.utf8.count +
                          (reference.versionKey?.utf8.count ?? 0) + 64
                  }
              }) <= limits.maxPayloadBytes,
              effects.reduce(0, { $0 + $1.undo.data.count }) <= limits.maxPayloadBytes,
              effects.reduce(0, { $0 + $1.redo.data.count }) <= limits.maxPayloadBytes else {
            suspend()
            return .failure(HistoryFailure(.hostProtocol, stage: .reconciliation, disposition: .suspended))
        }
        let transactionKey = history.records.transactionKey(try transaction.uuid(transaction.commandID))
        for (ordinal, effect) in effects.enumerated() {
            let key = "\(transactionKey):\(ordinal):\(effect.memberID.uuidString)"
            // The pending parent hides Actions until publish. Recording Off cascades
            // these temporary effects when its compact receipt finalizes.
            let action = history.records.insert(HistoryActionRecord.self)
            action.key = key
            action.transactionKey = transactionKey
            action.memberID = effect.memberID.uuidString
            action.ordinal = Int64(ordinal)
            action.kind = transaction.kind
            action.group = transaction
            try history.put(effect.undo, on: action, role: .undo)
            try history.put(effect.redo, on: action, role: .redo)
            try history.addResourceReferences(effect.resources,
                ownerType: transaction.recordsAction ? "action" : "session", ownerKey: key)
        }
        transaction.stage = "acceptancePending"
        try history.saveContext()
        return try transaction.recordsAction
            ? finalizeAccepted(transaction) : finalizeSessionAccepted(transaction)
    }

    func finalizeSessionAccepted(_ transaction: HistoryOperationRecord) throws -> HistoryResult {
        let token = try history.token(for: transaction)
        let groupID = token.command
        let kind = HistoryDeliveryKind(rawValue: transaction.kind ?? "") ?? .command
        let targetID = transaction.targetGroupID.flatMap(UUID.init(uuidString:))
        let effects = try stagedEffects(for: transaction)
        let receipt = history.records.insert(HistoryRetiredCommandRecord.self)
        receipt.key = history.records.transactionKey(token.command)
        receipt.scopeKey = scope.uuidString
        receipt.generationID = token.generation.uuidString
        receipt.commandID = token.command.uuidString
        receipt.fingerprint = transaction.fingerprint
        receipt.sequence = token.sequence
        receipt.groupID = groupID.uuidString
        let gap = history.records.insert(HistoryGapRecord.self)
        gap.key = UUID().uuidString
        gap.scopeKey = scope.uuidString
        gap.generationID = token.generation.uuidString
        gap.lowerExclusiveSequence = token.sequence - 1
        gap.upperInclusiveSequence = token.sequence
        context.delete(transaction)
        let scopeRow = try history.scopeRecord()
        positionPolicy.acceptTransientBoundary(sequence: token.sequence, scopeRow: scopeRow)
        scopeRow.committedVersion += 1
        try history.saveContext()
        // Reopening may finish a previous session’s accepted edit. Keep its receipt and gap,
        // but never resurrect that session’s in-memory Undo stack.
        guard token.sequence >= sessionStartSequence else {
            updateSnapshot()
            return .accepted(HistoryReceipt(token: token, groupID: groupID))
        }
        positionPolicy.accepted(
            kind: kind, groupID: groupID, targetID: targetID,
            effects: effects, maximumGroups: limits.maxUndoGroups)
        updateSnapshot()
        return .accepted(HistoryReceipt(token: token, groupID: groupID))
    }

    private func closeUsableFailure(_ failure: HistoryFailure,
                                    transaction: HistoryOperationRecord) throws -> HistoryResult {
        // A usable failure proves no effect, but does not authoritatively
        // reject the target's semantic Undo/Redo eligibility.
        let recorded = HistoryFailure(
            failure.cause, stage: failure.stage, disposition: .usable,
            underlyingDescription: failure.underlyingDescription.map { String($0.prefix(1_024)) }
        )
        transaction.failureCause = recorded.cause.rawValue
        transaction.failureStage = recorded.stage.rawValue
        transaction.failureDescription = recorded.underlyingDescription
        transaction.stage = "cancelled"
        transaction.discardExecutionMaterial()
        try history.saveContext()
        updateSnapshot()
        return .failure(recorded)
    }

    func finalizeAccepted(_ group: HistoryOperationRecord) throws -> HistoryResult {
        let kind = HistoryDeliveryKind(rawValue: group.kind ?? "") ?? .command
        // Finalization turns the prepared operation into its retained Undo Group in the same save.
        _ = try stagedEffects(for: group)
        group.preparedManifest = nil
        try linkCompensation(on: group, kind: kind)
        let retainedTarget: HistoryOperationRecord?
        if let targetKey = group.targetGroupID {
            retainedTarget = try history.records.groupRecord(key: targetKey)
        } else {
            retainedTarget = nil
        }
        let scopeRow = try history.scopeRecord()
        let tracksHeads = history.tracksHeads(scopeRow)
        // An ordinary edit after Undo supersedes the available Redo branch. A tracked empty
        // head proves there is no branch to fetch.
        let cutsRedo = kind == .command && (!tracksHeads || scopeRow.redoHeadKey != nil)
        positionPolicy.acceptedRetained(
            kind: kind, group: group, target: retainedTarget,
            redoBranch: cutsRedo ? try history.records.ordinaryGroups(state: "undone") : [])
        if tracksHeads {
            switch kind {
            case .command:
                group.previousUndoKey = scopeRow.undoHeadKey
                scopeRow.undoHeadKey = group.commandID
                scopeRow.redoHeadKey = nil
                scopeRow.redoDepth = 0
            case .undo:
                guard let retainedTarget, scopeRow.undoHeadKey == retainedTarget.commandID else {
                    throw HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
                }
                retainedTarget.nextRedoKey = scopeRow.redoHeadKey
                scopeRow.undoHeadKey = retainedTarget.previousUndoKey
                scopeRow.redoHeadKey = retainedTarget.commandID
                scopeRow.redoDepth += 1
            case .redo:
                guard let retainedTarget, scopeRow.redoHeadKey == retainedTarget.commandID else {
                    throw HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
                }
                scopeRow.undoHeadKey = retainedTarget.commandID
                scopeRow.redoHeadKey = retainedTarget.nextRedoKey
                scopeRow.redoDepth -= 1
            }
        } else {
            scopeRow.positionTracked = false
        }
        group.stage = "accepted"
        // Recovery follows every acceptance, including compensations. This link is
        // independent of the ordinary Undo and Redo heads above.
        group.previousAcceptedSequence = scopeRow.latestAcceptedSequence
        scopeRow.latestAcceptedSequence = group.sequence
        scopeRow.committedVersion += 1
        try history.saveContext()
        updateSnapshot()
        let token = try history.token(for: group)
        return .accepted(HistoryReceipt(token: token, groupID: token.command))
    }

    private func stagedEffects(for group: HistoryOperationRecord) throws -> [HistoryEffect] {
        let ids = try history.preparedIDs(group)
        let transactionKey = history.records.transactionKey(try group.uuid(group.commandID))
        let actions = try history.records.actions(in: group, ascending: true)
        guard group.stage == "acceptancePending", let kind = group.kind,
              HistoryDeliveryKind(rawValue: kind) != nil, ids.count == actions.count else {
            throw HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
        }
        return try actions.enumerated().map { ordinal, action in
            let id = ids[ordinal]
            guard action.ordinal == Int64(ordinal), action.memberID == id.uuidString,
                  action.transactionKey == transactionKey, action.kind == kind,
                  action.key == "\(transactionKey):\(ordinal):\(id.uuidString)" else {
                throw HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
            }
            return try HistoryEffect(memberID: id, undo: history.payload(on: action, role: .undo),
                                     redo: history.payload(on: action, role: .redo))
        }
    }

    private func linkCompensation(on group: HistoryOperationRecord, kind: HistoryDeliveryKind) throws {
        if kind == .redo, let original = group.targetGroupID {
            let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
                NSPredicate(format: "%K == %@ AND %K == %@",
                    #keyPath(HistoryOperationRecord.kind), HistoryDeliveryKind.undo.rawValue,
                    #keyPath(HistoryOperationRecord.targetGroupID), original))
            request.sortDescriptors = [
                NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: false),
            ]
            request.fetchLimit = 1
            guard let compensation = try context.fetch(request).first else {
                throw HistoryFailure(.hostProtocol, stage: .finalization, disposition: .suspended)
            }
            group.compensationGroupID = compensation.commandID
        }
    }

    func finalizeRejected(_ transaction: HistoryOperationRecord) throws -> HistoryResult {
        let kind = HistoryDeliveryKind(rawValue: transaction.kind ?? "") ?? .command
        let retainedTarget: HistoryOperationRecord?
        if let targetKey = transaction.targetGroupID {
            retainedTarget = try history.records.groupRecord(key: targetKey)
        } else {
            retainedTarget = nil
        }
        positionPolicy.prepareRejection(kind: kind, retainedTarget: retainedTarget)
        if retainedTarget != nil { try history.scopeRecord().positionTracked = false }
        transaction.stage = "rejected"
        transaction.discardExecutionMaterial()
        try history.saveContext()
        if kind != .command {
            positionPolicy.rejected(targetID: transaction.targetGroupID.flatMap(UUID.init(uuidString:)))
        }
        updateSnapshot()
        return .rejected
    }
}
