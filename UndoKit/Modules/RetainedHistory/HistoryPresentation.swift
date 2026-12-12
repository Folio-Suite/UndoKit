// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension RetainedHistory {
    func readIdentity() throws -> HistoryReadIdentity {
        guard !activity.closed else { throw HistoryFailure(.busy, stage: .admission, disposition: .usable) }
        let scopeRow = try history.scopeRecord()
        let floor = scopeRow.undoFloorSequence
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K >= %@", #keyPath(HistoryOperationRecord.sequence), NSNumber(value: floor)))
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: false)]
        request.fetchLimit = 1
        let latest = try context.fetch(request).first
        // A recording gap can put the most recent accepted group below the Undo floor. Never
        // present that old group as the current position.
        let currentAccepted = scopeRow.latestAcceptedSequence >= floor
            ? scopeRow.latestAcceptedSequence : 0
        guard (latest?.sequence ?? 0) == currentAccepted else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .usable)
        }
        return HistoryReadIdentity(scope: scope, generation: try scopeRow.uuid(scopeRow.generationID),
            committedVersion: scopeRow.committedVersion,
            latestAcceptedSequence: currentAccepted,
            latestGroupID: try latest?.uuid(latest?.commandID))
    }

    func presentation(forGroup id: UUID) throws -> HistoryPayload? {
        guard !activity.closed else { throw HistoryFailure(.busy, stage: .admission, disposition: .usable) }
        guard let row = try history.records.groupRecord(key: id.uuidString) else { return nil }
        guard row.presentationFamily != nil else { return nil }
        let value = try history.presentationPayload(on: row)
        guard value.data.count <= 4_096 else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        return value
    }

    func nativeActionNames(
        resolve: (HistoryPayload) throws -> String?
    ) throws -> (snapshot: HistorySnapshot, names: HistoryNativeActionNames) {
        guard !activity.closed else { throw HistoryFailure(.busy, stage: .admission, disposition: .usable) }
        let retained = try history.positionGroups()
        let undoRow = retained.invalidated ? nil : HistoryPositionPolicy.retainedTarget(
            for: .undo, groups: retained.groups)
        let redoRow = retained.invalidated ? nil : HistoryPositionPolicy.retainedTarget(
            for: .redo, groups: retained.groups)
        // Menu metadata is optional. A missing translation or unreadable label should fall
        // back to the native generic name without changing eligibility.
        func name(_ row: HistoryOperationRecord?) throws -> String {
            guard let row, let id = try? row.uuid(row.commandID),
                  let presentation = try? presentation(forGroup: id) else { return "" }
            return (try? resolve(presentation)) ?? ""
        }
        return (snapshot, try HistoryNativeActionNames(undo: name(undoRow), redo: name(redoRow)))
    }
}
