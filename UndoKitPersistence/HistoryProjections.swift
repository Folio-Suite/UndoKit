// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryDatabase {
    // Group references in SQLite across all scopes and owner types for this Retention Store.
    package func resourceCounts(in retentionStore: UUID, after cursor: (objectKey: String, versionKey: String?)?,
                                limit: Int) throws -> [NSDictionary] {
        guard let resourceEntityName = HistoryResourceRecord.fetchRequest().entityName else {
            throw HistoryDatabaseError(.compatibility)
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
        // The extra distinct key tells the caller whether the last returned key is a continuation.
        request.fetchLimit = limit + 1
        return try context.fetch(request)
    }

    package func visitReceipts(in scope: UUID, generation: UUID, stages: [String],
                               visit: (String?, Int64?, String?) throws -> Void) throws {
        // Project identities before opening a document. Neither payloads nor managed objects are needed.
        for record in [HistoryOperationRecord.self, HistoryRetiredCommandRecord.self] as [NSManagedObject.Type] {
            let request = NSFetchRequest<NSDictionary>(entityName: NSStringFromClass(record))
            let command = #keyPath(HistoryOperationRecord.commandID)
            let sequence = #keyPath(HistoryOperationRecord.sequence)
            let stage = #keyPath(HistoryOperationRecord.stage)
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = [command, sequence]
            let inScope = NSPredicate(format: "%K == %@ AND %K == %@",
                                      #keyPath(HistoryOperationRecord.scopeKey), scope.uuidString,
                                      #keyPath(HistoryOperationRecord.generationID), generation.uuidString)
            request.predicate = inScope
            if record == HistoryOperationRecord.self {
                request.propertiesToFetch?.append(stage)
                let delivered = NSPredicate(format: "%K IN %@", stage, stages)
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [inScope, delivered])
            }
            for row in try context.fetch(request) {
                try visit(row[command] as? String, row[sequence] as? Int64, row[stage] as? String)
            }
        }
    }
}
