// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryStore {
    func requiredObjectsForRetention(in retentionStore: UUID,
                                     after cursor: HistoryObjectReference?,
                                     limit: Int) throws -> HistoryRequiredObjectPage {
        guard !closed, limit > 0, limit <= limits.maxReadPage,
              cursor?.versionKey?.isEmpty != true,
              cursor == nil || cursor?.storeID == retentionStore else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        guard let resourceEntityName = HistoryResourceRecord.fetchRequest().entityName else {
            throw HistoryFailure(.compatibility, stage: .admission, disposition: .usable)
        }
        let request = NSFetchRequest<NSDictionary>(entityName: resourceEntityName)
        var clauses = ["\(#keyPath(HistoryResourceRecord.storeID)) == %@"]
        var values: [Any] = [retentionStore.uuidString]
        if let cursor {
            clauses.append(
                "(\(#keyPath(HistoryResourceRecord.objectKey)) > %@ OR " +
                "(\(#keyPath(HistoryResourceRecord.objectKey)) == %@ AND " +
                "\(#keyPath(HistoryResourceRecord.versionKey)) > %@))"
            )
            values += [cursor.objectKey, cursor.objectKey, cursor.versionKey ?? ""]
        }
        request.predicate = NSPredicate(format: clauses.joined(separator: " AND "), argumentArray: values)
        request.resultType = .dictionaryResultType
        let keys = [#keyPath(HistoryResourceRecord.objectKey), #keyPath(HistoryResourceRecord.versionKey)]
        let count = NSExpressionDescription()
        count.name = "referenceCount"
        count.expression = NSExpression(forFunction: "count:", arguments: [NSExpression(forKeyPath: keys[0])])
        count.expressionResultType = .integer64AttributeType
        request.propertiesToGroupBy = keys
        request.propertiesToFetch = [keys[0], keys[1], count]
        request.sortDescriptors = [
            NSSortDescriptor(key: #keyPath(HistoryResourceRecord.objectKey), ascending: true),
            NSSortDescriptor(key: #keyPath(HistoryResourceRecord.versionKey), ascending: true),
        ]
        request.fetchLimit = limit + 1
        let rows = try context.fetch(request)
        let pageRows = rows.prefix(limit)
        let objects = try pageRows.map { row -> HistoryRequiredObject in
            let objectKey = row[#keyPath(HistoryResourceRecord.objectKey)] as? String ?? ""
            let versionKey = row[#keyPath(HistoryResourceRecord.versionKey)] as? String ?? ""
            guard let count = row["referenceCount"] as? Int, count > 0 else {
                throw HistoryFailure(.storage, stage: .admission, disposition: .suspended)
            }
            return HistoryRequiredObject(reference: HistoryObjectReference(
                storeID: retentionStore, objectKey: objectKey,
                versionKey: versionKey.isEmpty ? nil : versionKey), referenceCount: count)
        }
        return HistoryRequiredObjectPage(objects: objects,
            nextCursor: rows.count > limit ? objects.last?.reference : nil)
    }

    func isRetentionCleanupPending(for retentionStore: UUID) throws -> Bool {
        let request = HistoryCleanupRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "\(#keyPath(HistoryCleanupRecord.key)) == %@", retentionStore.uuidString)
        request.fetchLimit = 1
        return try !context.fetch(request).isEmpty
    }

    func performRequiredObjectCleanup(
        in retentionStore: UUID,
        cleanup: @MainActor (HistoryStore) async throws -> Void
    ) async throws {
        try await activity.withMaintenance(in: self) {
            let pending = HistoryOperationRecord.fetchRequest()
            pending.predicate = NSPredicate(format: "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
                "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
                "\(#keyPath(HistoryOperationRecord.stage)) != %@",
                                            "accepted", "rejected", "cancelled")
            pending.fetchLimit = 1
            guard try context.fetch(pending).isEmpty else {
                throw HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)
            }
            try await cleanup(self)
            let request = HistoryCleanupRecord.fetchRequest()
            request.predicate = NSPredicate(
                format: "\(#keyPath(HistoryCleanupRecord.key)) == %@", retentionStore.uuidString)
            for row in try context.fetch(request) { context.delete(row) }
            do { try context.save() } catch {
                context.rollback()
                noteWriteFailure()
                throw HistoryFailure(.storage, stage: .finalization, disposition: .suspended)
            }
        }
    }
}
