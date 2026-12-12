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
        let rows = try Self.withDatabaseErrors {
            try database.resourceCounts(in: retentionStore, after: cursor.map { ($0.objectKey, $0.versionKey) },
                                        limit: limit)
        }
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
            let pending = HistoryOperationRecord.pending()
            pending.fetchLimit = 1
            guard try context.fetch(pending).isEmpty else {
                throw HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)
            }
            // Keep the durable marker until the host completes cleanup. A failed save can require a retry
            // even after the host committed its own deletion.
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
