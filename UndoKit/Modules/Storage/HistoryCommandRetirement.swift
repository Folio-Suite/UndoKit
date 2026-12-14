// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryScopeStorage {
    enum Retirement {
        case recordingOff
        case pruning

        func permits(_ operation: HistoryOperationRecord) -> Bool {
            switch self {
            case .recordingOff: !operation.recordsAction && operation.stage == "acceptancePending"
            case .pruning: operation.recordsAction && operation.stage == "accepted"
            }
        }
    }

    /// Stage the evidence for an exact retry and the missing effect together.
    /// The caller saves these changes with its position or resource updates.
    func stageRetirement(of operation: HistoryOperationRecord, for reason: Retirement) throws -> HistoryReceipt {
        guard operation.managedObjectContext === context, !operation.isDeleted,
              operation.scopeKey == scope.uuidString, reason.permits(operation),
              let fingerprint = operation.fingerprint, (1...4096).contains(fingerprint.count),
              let token = try? token(for: operation), token.sequence > 0 else {
            throw invalidRetirement
        }
        let row = try scopeRecord()
        guard token.generation == (try row.generationUUID()), token.sequence < row.nextSequence else {
            throw invalidRetirement
        }

        let receipt = HistoryReceipt(token: token, groupID: token.command)
        let retired = records.insert(HistoryRetiredCommandRecord.self)
        retired.key = records.transactionKey(token.command)
        retired.scopeKey = token.scope.uuidString
        retired.generationID = token.generation.uuidString
        retired.commandID = token.command.uuidString
        retired.fingerprint = fingerprint
        retired.sequence = token.sequence
        retired.groupID = receipt.groupID.uuidString

        let gap = records.insert(HistoryGapRecord.self)
        gap.key = UUID().uuidString
        gap.scopeKey = token.scope.uuidString
        gap.generationID = token.generation.uuidString
        gap.lowerExclusiveSequence = token.sequence - 1
        gap.upperInclusiveSequence = token.sequence
        context.delete(operation)
        return receipt
    }

    private var invalidRetirement: HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
    }
}
