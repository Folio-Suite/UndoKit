// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryScopeStorage {
    func valid(_ resources: [HistoryObjectReference]) -> Bool {
        Self.valid(resources)
    }

    nonisolated static func valid(_ resources: [HistoryObjectReference]) -> Bool {
        resources.count <= 1_000 && Set(resources).count == resources.count &&
        resources.allSatisfy { reference in
            !reference.objectKey.isEmpty && reference.objectKey.utf8.count <= 512 &&
            !reference.objectKey.contains("\0") &&
            reference.versionKey?.isEmpty != true &&
            (reference.versionKey?.utf8.count ?? 0) <= 256 &&
            reference.versionKey?.contains("\0") != true
        }
    }

    func addResourceReferences(_ resources: [HistoryObjectReference],
                               ownerType: String, ownerKey: String) throws {
        for reference in resources {
            let row = records.insert(HistoryResourceRecord.self)
            row.storeID = reference.storeID.uuidString
            row.objectKey = reference.objectKey
            // Use a single sentinel for unversioned references so grouping and cursors share an order.
            row.versionKey = reference.versionKey ?? ""
            row.ownerType = ownerType
            row.ownerKey = ownerKey
        }
    }

    func removeResourceReferences(ownerType: String, ownerKeys: [String]) throws {
        // Bound SQL parameters even when a retained page contains many multi-member groups.
        for start in stride(from: 0, to: ownerKeys.count, by: 256) {
            let keys = Array(ownerKeys[start..<min(start + 256, ownerKeys.count)])
            let rows = try records.fetch(HistoryResourceRecord.self, predicate: NSPredicate(
                format: "%K == %@ AND %K IN %@", #keyPath(HistoryResourceRecord.ownerType),
                ownerType, #keyPath(HistoryResourceRecord.ownerKey), keys))
            try removeResourceReferences(rows)
        }
    }

    func removeResourceReferences(_ rows: [HistoryResourceRecord]) throws {
        // Save each affected Retention Store's cleanup marker with the removals. Other owners may
        // still hold the same reference, so the marker only signals that the host should check.
        for storeID in Set(rows.compactMap(\.storeID))
        where try records.fetchOne(HistoryCleanupRecord.self, keyPath: \.key, key: storeID) == nil {
            records.insert(HistoryCleanupRecord.self).key = storeID
        }
        for row in rows { context.delete(row) }
    }

    func retiredCommandReceipt(key: String, fingerprint: Data) throws -> HistoryReceipt? {
        guard let row = try records.fetchOne(HistoryRetiredCommandRecord.self, keyPath: \.key, key: key)
        else { return nil }
        // Pruning or Recording Off preserves the Command's identity and original intent for retries.
        guard row.fingerprint == fingerprint else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        return HistoryReceipt(token: HistoryToken(scope: scope,
            generation: try row.uuid(row.generationID), sequence: row.sequence,
            command: try row.uuid(row.commandID)), groupID: try row.uuid(row.groupID))
    }
}
