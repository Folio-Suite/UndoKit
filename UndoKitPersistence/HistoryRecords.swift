// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// Scoped operation queries and typed record access in the store's main-actor context.
@MainActor package struct HistoryRecords {
    private let context: NSManagedObjectContext
    private let scope: UUID

    package init(context: NSManagedObjectContext, scope: UUID) {
        self.context = context
        self.scope = scope
    }

    package func pendingOperations() throws -> [HistoryOperationRecord] {
        let request = HistoryOperationRecord.pending(in: scope)
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: true)]
        return try context.fetch(request)
    }

    package func actions(in group: HistoryOperationRecord, ascending: Bool) throws -> [HistoryActionRecord] {
        try fetch(HistoryActionRecord.self,
            predicate: NSPredicate(format: "%K == %@", #keyPath(HistoryActionRecord.group), group),
            sort: [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: ascending)])
    }

    package func page(after sequence: Int64?, limit: Int) throws -> [HistoryOperationRecord] {
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K > %@", #keyPath(HistoryOperationRecord.sequence), NSNumber(value: sequence ?? 0)))
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: true)]
        request.fetchLimit = limit
        return try context.fetch(request)
    }

    package func ordinaryGroups(state: String) throws -> [HistoryOperationRecord] {
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K == %@ AND %K == %@",
                #keyPath(HistoryOperationRecord.kind), "command",
                #keyPath(HistoryOperationRecord.state), state))
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: true)]
        return try context.fetch(request)
    }

    package func groupRecord(key: String) throws -> HistoryOperationRecord? {
        let operation = try operation(commandID: key)
        return operation?.stage == "accepted" ? operation : nil
    }

    package func operation(commandID: String) throws -> HistoryOperationRecord? {
        let request = HistoryOperationRecord.fetchRequest()
        request.predicate = NSPredicate(format: "%K == %@ AND %K == %@",
            #keyPath(HistoryOperationRecord.scopeKey), scope.uuidString,
            #keyPath(HistoryOperationRecord.commandID), commandID)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    package func transactionKey(_ id: UUID) -> String { scope.uuidString + ":" + id.uuidString }

    package func insert<Record: HistoryManagedRecord>(_ type: Record.Type) -> Record {
        guard let name = type.fetchRequest().entityName,
              let entity = NSEntityDescription.entity(forEntityName: name, in: context) else {
            preconditionFailure("Missing UndoKit entity for \(type)")
        }
        return Record(entity: entity, insertInto: context)
    }

    package func fetchOne<Record: HistoryManagedRecord>(
        _ type: Record.Type, keyPath: KeyPath<Record, String?>, key: String
    ) throws -> Record? {
        try fetch(type, predicate: NSPredicate(
            format: "%K == %@", NSExpression(forKeyPath: keyPath).keyPath, key
        )).first
    }

    // The generic fetch takes the full predicate. Callers supply a scope clause when needed.
    package func fetch<Record: HistoryManagedRecord>(
        _ type: Record.Type,
        predicate: NSPredicate? = nil,
        sort: [NSSortDescriptor] = []
    ) throws -> [Record] {
        let request = type.fetchRequest()
        request.fetchBatchSize = 256
        request.predicate = predicate
        request.sortDescriptors = sort
        return try context.fetch(request)
    }
}
