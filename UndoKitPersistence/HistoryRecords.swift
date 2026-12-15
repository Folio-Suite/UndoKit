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

extension HistoryRecords {
    package func acceptedGroup(at sequence: Int64) throws -> HistoryOperationRecord? {
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K == %@", #keyPath(HistoryOperationRecord.sequence), NSNumber(value: sequence)))
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    package func acceptedCount(after lower: Int64, before upper: Int64, kinds: [String]) throws -> Int {
        let key = #keyPath(HistoryOperationRecord.sequence)
        let filter = NSPredicate(format: "%K > %@ AND %K < %@ AND %K IN %@",
                                 key, NSNumber(value: lower), key, NSNumber(value: upper),
                                 #keyPath(HistoryOperationRecord.kind), kinds)
        return try context.count(for: HistoryOperationRecord.retainedGroups(in: scope, matching: filter))
    }

    package func hasGap(lowerExclusive lower: Int64, upperInclusive upper: Int64) throws -> Bool {
        guard upper > lower else { return false }
        let request = HistoryGapRecord.fetchRequest()
        request.predicate = NSPredicate(
            format: "\(#keyPath(HistoryGapRecord.scopeKey)) == %@ AND " +
                "\(#keyPath(HistoryGapRecord.lowerExclusiveSequence)) < %@ AND " +
                "\(#keyPath(HistoryGapRecord.upperInclusiveSequence)) > %@",
            scope.uuidString, NSNumber(value: upper), NSNumber(value: lower))
        request.fetchLimit = 1
        return try !context.fetch(request).isEmpty
    }
}

extension HistoryRecords {
    package func children(parent: UUID?, after sequence: Int64, limit: Int) throws -> [HistoryOperationRecord] {
        let key = #keyPath(HistoryOperationRecord.previousUndoKey)
        let filter = parent.map { NSPredicate(format: "%K == %@", key, $0.uuidString) }
            ?? NSPredicate(format: "%K == nil", key)
        return try commands(after: sequence, ascending: true, matching: filter, limit: limit)
    }

    package func newestCommands(before sequence: Int64, limit: Int) throws -> [HistoryOperationRecord] {
        try commands(after: sequence, ascending: false, matching: nil, limit: limit)
    }

    private func commands(after sequence: Int64, ascending: Bool, matching filter: NSPredicate?,
                          limit: Int) throws -> [HistoryOperationRecord] {
        let key = #keyPath(HistoryOperationRecord.sequence)
        let match = NSPredicate(format: ascending ? "%K == %@ AND %K > %@" : "%K == %@ AND %K < %@",
                                #keyPath(HistoryOperationRecord.kind), "command", key, NSNumber(value: sequence))
        let predicate = filter.map { NSCompoundPredicate(andPredicateWithSubpredicates: [match, $0]) } ?? match
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching: predicate)
        request.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        request.fetchLimit = limit
        return try context.fetch(request)
    }

    // One distinct key per candidate, even if a fork has thousands of children.
    package func parentKeys(in candidates: [String]) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let key = #keyPath(HistoryOperationRecord.previousUndoKey)
        let request = NSFetchRequest<NSDictionary>(entityName: "HistoryOperationRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = [key]
        request.returnsDistinctResults = true
        request.predicate = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K == %@ AND %K IN %@", #keyPath(HistoryOperationRecord.kind),
                        "command", key, candidates)).predicate
        request.fetchLimit = candidates.count
        return Set(try context.fetch(request).compactMap { $0[key] as? String })
    }

    package func checkpointMetadata(after sequence: Int64, limit: Int) throws -> [NSDictionary] {
        // Project just the metadata. Fetching managed objects here would include full host state.
        let request = NSFetchRequest<NSDictionary>(entityName: "HistoryCheckpointRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["key", "sequence", "name", "recordedAt", "latestAcceptedSequence"]
        request.predicate = NSPredicate(format: "scopeKey == %@ AND sequence > %@",
                                        scope.uuidString, NSNumber(value: sequence))
        request.sortDescriptors = [NSSortDescriptor(key: "sequence", ascending: true)]
        request.fetchLimit = limit
        return try context.fetch(request)
    }

    package func gaps(after sequence: Int64, ascending: Bool, limit: Int) throws -> [HistoryGapRecord] {
        let request = HistoryGapRecord.fetchRequest()
        let key = #keyPath(HistoryGapRecord.upperInclusiveSequence)
        request.predicate = NSPredicate(format: "%K == %@ AND %K > %@", #keyPath(HistoryGapRecord.scopeKey),
                                        scope.uuidString, key, NSNumber(value: sequence))
        request.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        request.fetchLimit = limit
        return try context.fetch(request)
    }
}
