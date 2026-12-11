// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryStore {
    /// Both URLs are private to the migration. Only the caller publishes a validated, closed destination.
    static func convertV1(from snapshotURL: URL, to destinationURL: URL, workingIdentity: UUID,
                          provenance: Data, duringConversion: () throws -> Void) throws {
        guard storeArtifactURLs(at: destinationURL).allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) })
        else { throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable) }

        // Core Data caches compiled models. A subsequent load can return a model already in use.
        guard let model = try legacyModel().copy() as? NSManagedObjectModel else {
            throw HistoryFailure(.compatibility, stage: .admission, disposition: .usable)
        }
        // The names of some V1 classes survive in V2, but their attribute types changed.
        // Give this coordinator plain managed objects so it never uses a V2 accessor on V1 data.
        for entity in model.entities { entity.managedObjectClassName = "NSManagedObject" }
        let reader = NSPersistentStoreCoordinator(managedObjectModel: model)
        let old: NSPersistentStore
        do {
            old = try reader.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                at: snapshotURL, options: [
                    NSReadOnlyPersistentStoreOption: true,
                    NSMigratePersistentStoresAutomaticallyOption: false,
                    NSInferMappingModelAutomaticallyOption: false,
                ])
        } catch {
            throw HistoryFailure(openCause(for: error), stage: .admission, disposition: .usable,
                                 underlyingDescription: String(describing: error))
        }
        defer { if reader.persistentStores.contains(old) { try? reader.remove(old) } }
        let source = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        source.persistentStoreCoordinator = reader
        source.undoManager = nil
        let registrations = try source.fetch(NSFetchRequest<NSManagedObject>(entityName: "HistoryStoreRecord"))
        guard registrations.count == 1, let primary = registrations.first, primary.v1String("key") == "primary"
        else { throw V1Conversion.invalid("store registration") }
        let storeID = try primary.v1ID("storeID")
        guard try primary.v1ID("workingID") == workingIdentity else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        let container = try makeContainer(at: destinationURL, readOnly: false, standalone: true)
        let writer = container.persistentStoreCoordinator
        defer { for store in writer.persistentStores { try? writer.remove(store) } }
        let store = HistoryStore(url: destinationURL, workingIdentity: workingIdentity, storeIdentity: storeID,
            access: .readWrite, limits: HistoryLimits(), container: container, lockDescriptor: -1)
        guard writer.persistentStores.count == 1, let staged = writer.persistentStores.first else {
            throw V1Conversion.invalid("destination store")
        }
        var metadata = writer.metadata(for: staged)
        metadata[HistoryMigrationProvenance.metadataKey] = provenance
        writer.setMetadata(metadata, for: staged)
        let conversion = V1Conversion(source: source, store: store)
        try conversion.run(duringConversion: duringConversion)
        source.reset()
        try reader.remove(old)
        for store in writer.persistentStores { try writer.remove(store) }
    }
}

@MainActor final class V1Conversion {
    let source: NSManagedObjectContext
    let store: HistoryStore
    var destination: NSManagedObjectContext { store.context }

    struct Scope {
        let history: HistoryScopeStorage
        let generation: String
        let nextSequence: Int64
        var sequences: Set<Int64> = []
        var retiredSequences: Set<Int64> = []
        var predecessors: [Int64: Int64] = [:]
        var groupSequences: Set<Int64> = []
        var acceptedSequences: Set<Int64> = [0]
    }

    var scopes: [String: Scope] = [:]
    var commandKeys: Set<String> = []
    var retiredKeys: [String: Int64] = [:]
    var referencedOwners: Set<String> = []
    var checkpoints: Set<String> = []
    struct Group {
        let objectID: NSManagedObjectID
        let sequence: Int64
        let kind: String
        let source: String?
        let compensation: String?
    }
    var groups: [String: Group] = [:]
    var memberCount = 0
    var actionCount = 0
    var resourceOwners: [String: (type: String, key: String)] = [:]
    var dirtyBytes = 0

    init(source: NSManagedObjectContext, store: HistoryStore) {
        self.source = source
        self.store = store
    }

    nonisolated static func invalid(_ field: String) -> HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .admission, disposition: .usable,
                       underlyingDescription: "Invalid V1 history: " + field)
    }

    func run(duringConversion: () throws -> Void) throws {
        try visit("HistoryStoreRecord") { _ = try copy($0) }
        try visit("HistoryScopeRecord", convertScope)
        try duringConversion()
        let owners = NSFetchRequest<NSDictionary>(entityName: "HistoryResourceRecord")
        owners.resultType = .dictionaryResultType
        owners.propertiesToFetch = ["ownerKey"]
        owners.returnsDistinctResults = true
        referencedOwners = Set(try source.fetch(owners).compactMap { $0["ownerKey"] as? String })
        try visit("HistoryRetiredCommandRecord", convertReceipt)
        try visit("HistoryGroupRecord") { row in
            let prefix = try row.v1ID("scopeKey").uuidString + ":"
            let key = try prefix + row.v1ID("key").uuidString
            let group = try Group(objectID: row.objectID, sequence: row.v1Integer("sequence"),
                                  kind: row.v1String("kind") ?? "",
                                  source: row.v1String("sourceGroupID").map { prefix + $0 },
                                  compensation: row.v1String("compensationGroupID").map { prefix + $0 })
            guard groups.updateValue(group, forKey: key) == nil else { throw Self.invalid("duplicate group") }
        }
        try validateGroupLinks()
        try visit("HistoryTransactionRecord", convertTransaction)
        let members = NSFetchRequest<NSFetchRequestResult>(entityName: "HistoryMemberRecord")
        let actions = NSFetchRequest<NSFetchRequestResult>(entityName: "HistoryActionRecord")
        guard groups.isEmpty, try source.count(for: members) == memberCount,
              try source.count(for: actions) == actionCount
        else { throw Self.invalid("unowned group, member or action") }
        try visit("HistoryCheckpointRecord", convertCheckpoint)
        try visit("HistoryGapRecord", convertGap)
        try visit("HistoryHoldRecord", convertHold)
        try visit("HistoryCleanupRecord") { row in
            _ = try row.v1ID("key")
            _ = try copy(row)
        }
        try visit("HistoryResourceRecord", convertResource)
        for scope in scopes.values {
            let row = try scope.history.scopeRecord()
            guard scope.retiredSequences.isEmpty, (scope.groupSequences.max() ?? 0) == row.latestAcceptedSequence else {
                throw Self.invalid("missing receipt, gap or latest retained group")
            }
            try validatePredecessors(in: scope)
            try rebuildPosition(in: scope.history)
            try flush()
        }
    }

    private func validatePredecessors(in scope: Scope) throws {
        // V1 uses identical receipts for pruned groups and Recording Off operations. A group
        // or checkpoint that names a retired predecessor proves it once advanced the chain.
        let witnessedGroups = scope.groupSequences.union(scope.predecessors.values)
        guard witnessedGroups.isSubset(of: scope.acceptedSequences) else {
            throw Self.invalid("missing accepted predecessor")
        }
        var previous: Int64 = 0
        for sequence in witnessedGroups.union(scope.predecessors.keys).sorted() {
            if let recorded = scope.predecessors[sequence], recorded != previous {
                throw Self.invalid("inconsistent accepted predecessor")
            }
            if witnessedGroups.contains(sequence) { previous = sequence }
        }
    }

    // A bounded V1 prune can already have retired a related group. In that case its exact
    // earlier receipt survives, though its kind and source are no longer available.
    private func validateGroupLinks() throws {
        for group in groups.values {
            if let key = group.source {
                if let source = groups[key] {
                    guard source.kind == "command", source.sequence < group.sequence
                    else { throw Self.invalid("group source") }
                } else {
                    guard let sequence = retiredKeys[key], sequence < group.sequence
                    else { throw Self.invalid("missing group source") }
                }
            }
            if let key = group.compensation {
                if let undo = groups[key] {
                    guard undo.kind == "undo", undo.source == group.source, undo.sequence < group.sequence
                    else { throw Self.invalid("compensation source") }
                } else {
                    guard let sequence = retiredKeys[key], sequence < group.sequence
                    else { throw Self.invalid("missing compensation") }
                }
            }
        }
    }

    /// Retain only object IDs across batches. A large payload group is flushed independently.
    func visit(_ name: String, _ body: (NSManagedObject) throws -> Void) throws {
        let request = NSFetchRequest<NSManagedObjectID>(entityName: name)
        request.resultType = .managedObjectIDResultType
        request.includesPropertyValues = false
        let ids = try source.fetch(request)
        for start in stride(from: 0, to: ids.count, by: 32) {
            try autoreleasepool {
                let batch = Array(ids[start..<min(start + 32, ids.count)])
                let rows = NSFetchRequest<NSManagedObject>(entityName: name)
                rows.predicate = NSPredicate(format: "SELF IN %@", batch)
                let found = try source.fetch(rows)
                guard found.count == batch.count else { throw Self.invalid(name) }
                for row in found {
                    try autoreleasepool { try body(row) }
                    if dirtyBytes >= 8 * 1024 * 1024 { try flush() }
                }
                try flush()
                source.reset()
            }
        }
    }

    func flush() throws {
        if destination.hasChanges { try destination.save() }
        destination.reset()
        dirtyBytes = 0
    }

    func copy(_ source: NSManagedObject, excluding: Set<String> = []) throws -> NSManagedObject {
        guard let name = source.entity.name else { throw Self.invalid("unnamed record") }
        let target = NSEntityDescription.insertNewObject(forEntityName: name, into: destination)
        try copyAttributes(from: source, to: target, excluding: excluding)
        return target
    }

    func copyAttributes(from source: NSManagedObject, to target: NSManagedObject,
                        excluding: Set<String>) throws {
        for (key, attribute) in source.entity.attributesByName where !excluding.contains(key) {
            guard target.entity.attributesByName[key]?.attributeType == attribute.attributeType
            else { throw Self.invalid(key) }
            let value = source.value(forKey: key)
            guard attribute.isOptional || value != nil else { throw Self.invalid(key) }
            target.setValue(value, forKey: key)
        }
    }

    func convertScope(_ row: NSManagedObject) throws {
        let id = try row.v1ID("key")
        let generation = try row.v1ID("generationID")
        let next = try row.v1Integer("nextSequence")
        guard try row.v1ID("workingID") == store.workingIdentity else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        guard next > 0, try (0..<next).contains(row.v1Integer("latestAcceptedSequence")),
              try (0..<next).contains(row.v1Integer("currentBaselineSequence")),
              try (0...next).contains(row.v1Integer("undoFloorSequence")),
              try (0...next).contains(row.v1Integer("offStartSequence")),
              try row.v1Integer("committedVersion") >= 0, scopes[id.uuidString] == nil
        else { throw Self.invalid("scope position") }
        let history = HistoryScopeStorage(store: store, scope: id, limits: store.limits)
        scopes[id.uuidString] = Scope(history: history, generation: generation.uuidString, nextSequence: next)
        _ = try copy(row)
    }

    func scope(for row: NSManagedObject) throws -> HistoryScopeStorage {
        let key = try row.v1ID("scopeKey").uuidString
        guard let scope = scopes[key],
              row.entity.attributesByName["generationID"] == nil || row.v1String("generationID") == scope.generation
        else { throw Self.invalid("scope or generation") }
        return scope.history
    }

    func reserveSequence(on row: NSManagedObject, in history: HistoryScopeStorage) throws {
        let key = history.scope.uuidString, sequence = try row.v1Integer("sequence")
        guard let next = scopes[key]?.nextSequence, (1..<next).contains(sequence),
              scopes[key]?.sequences.insert(sequence).inserted == true
        else { throw Self.invalid("duplicate or out-of-range sequence") }
    }

    func reserveCommand(on row: NSManagedObject, in history: HistoryScopeStorage) throws -> String {
        try reserveSequence(on: row, in: history)
        let id = try row.v1ID("commandID")
        let key = history.transactionKey(id)
        guard row.v1String("groupID") == id.uuidString, row.v1String("key") == key,
              commandKeys.insert(key).inserted, let fingerprint = row.value(forKey: "fingerprint") as? Data,
              (1...4096).contains(fingerprint.count) else { throw Self.invalid("command receipt") }
        return key
    }
}

extension NSManagedObject {
    func v1String(_ key: String) -> String? { value(forKey: key) as? String }

    func v1ID(_ key: String) throws -> UUID {
        guard let raw = v1String(key), let id = UUID(uuidString: raw), raw == id.uuidString
        else { throw V1Conversion.invalid(key) }
        return id
    }

    func v1Integer(_ key: String) throws -> Int64 {
        guard let value = value(forKey: key) as? NSNumber else { throw V1Conversion.invalid(key) }
        return value.int64Value
    }
}
