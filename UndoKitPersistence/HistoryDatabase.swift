// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

package struct HistoryDatabaseError: Error {
    package enum Cause { case compatibility, migrationRequired, corruptHistory, unavailableStore, cleanup }
    package let cause: Cause
    package let detail: String?

    init(_ cause: Cause, underlying error: Error? = nil) {
        self.cause = cause
        detail = error.map { String(describing: $0) }
    }
}

/// Owns the compiled models and all store-loading policy, including the
/// read-only V1 coordinator used during explicit conversion.
@MainActor package final class HistoryDatabase {
    #if DEBUG
    @TaskLocal package static var beforeClose: (@MainActor @Sendable () throws -> Void)?
    #endif

    private let container: NSPersistentContainer
    private let url: URL
    package var context: NSManagedObjectContext { container.viewContext }

    package init(at url: URL, readOnly: Bool, standalone: Bool = false) throws {
        self.url = url
        container = try Self.makeContainer(at: url, readOnly: readOnly, standalone: standalone)
    }

    package func close() throws {
        #if DEBUG
        try Self.beforeClose?()
        #endif
        let coordinator = container.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }

    package var migrationProvenance: Data? {
        let coordinator = container.persistentStoreCoordinator
        return coordinator.persistentStores.first.flatMap {
            coordinator.metadata(for: $0)[StoreMigration.provenanceMetadataKey] as? Data
        }
    }

    package func setMigrationProvenance(_ data: Data) throws {
        let coordinator = container.persistentStoreCoordinator
        guard coordinator.persistentStores.count == 1, let staged = coordinator.persistentStores.first else {
            throw HistoryDatabaseError(.corruptHistory)
        }
        var metadata = coordinator.metadata(for: staged)
        metadata[StoreMigration.provenanceMetadataKey] = data
        coordinator.setMetadata(metadata, for: staged)
    }

    package func createClosedCopy(at destination: URL, afterCopy: () throws -> Void) throws {
        let options: [AnyHashable: Any] = [NSSQLitePragmasOption: ["journal_mode": "DELETE"]]
        // Copy through Core Data: committed pages may still live in the WAL.
        try container.persistentStoreCoordinator.replacePersistentStore(at: destination,
            destinationOptions: options, withPersistentStoreFrom: url,
            sourceOptions: nil, ofType: NSSQLiteStoreType)
        try afterCopy()
        // Open and close in DELETE mode so the host receives a standalone database.
        let copied = NSPersistentStoreCoordinator(managedObjectModel: container.managedObjectModel)
        do {
            let snapshotStore = try copied.addPersistentStore(ofType: NSSQLiteStoreType,
                configurationName: nil, at: destination, options: options)
            try copied.remove(snapshotStore)
        } catch {
            for store in copied.persistentStores { try copied.remove(store) }
            throw error
        }
        guard !FileManager.default.fileExists(atPath: destination.path + "-wal") else {
            throw CocoaError(.fileWriteUnknown)
        }
        let sharedMemory = URL(fileURLWithPath: destination.path + "-shm")
        if FileManager.default.fileExists(atPath: sharedMemory.path) {
            try FileManager.default.removeItem(at: sharedMemory)
        }
    }

    private static func bundledModelDirectory() throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: HistoryScopeRecord.self)
        #endif
        guard let url = bundle.url(forResource: "History", withExtension: "momd") else {
            throw HistoryDatabaseError(.compatibility)
        }
        return url
    }

    private static func legacyModel() throws -> NSManagedObjectModel {
        let url = try bundledModelDirectory().appendingPathComponent("HistoryV1.mom")
        guard let model = NSManagedObjectModel(contentsOf: url) else {
            throw HistoryDatabaseError(.compatibility)
        }
        return model
    }

    private static func makeContainer(
        at url: URL, readOnly: Bool, standalone: Bool = false
    ) throws -> NSPersistentContainer {
        guard let model = try NSManagedObjectModel(contentsOf: bundledModelDirectory()) else {
            throw HistoryDatabaseError(.compatibility)
        }
        let container = NSPersistentContainer(name: "History", managedObjectModel: model)
        let description = NSPersistentStoreDescription(url: url)
        description.type = NSSQLiteStoreType
        // Store loading must complete before register(mode:) inspects durable identity.
        // The local loadError below relies on synchronous store addition; async public
        // opening does not make this Core Data configuration callback asynchronous.
        // https://developer.apple.com/documentation/coredata/nspersistentstoredescription/shouldaddstoreasynchronously
        description.shouldAddStoreAsynchronously = false
        // V1 requires semantic conversion and a recoverable handoff. Opening only detects it.
        description.shouldMigrateStoreAutomatically = false
        description.shouldInferMappingModelAutomatically = false
        if standalone {
            description.setOption(["journal_mode": "DELETE"] as NSDictionary, forKey: NSSQLitePragmasOption)
        }
        if readOnly { description.setOption(true as NSNumber, forKey: NSReadOnlyPersistentStoreOption) }
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError {
            for persistentStore in container.persistentStoreCoordinator.persistentStores {
                do { try container.persistentStoreCoordinator.remove(persistentStore) } catch {
                    throw HistoryDatabaseError(.cleanup, underlying: error)
                }
            }
            var cause = openCause(for: loadError)
            if readOnly, case .compatibility = cause,
               let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                   ofType: NSSQLiteStoreType, at: url, options: [NSReadOnlyPersistentStoreOption: true]),
               try legacyModel().isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
                cause = .migrationRequired
            }
            throw HistoryDatabaseError(cause, underlying: loadError)
        }
        return container
    }

    private static func openCause(for error: Error) -> HistoryDatabaseError.Cause {
        var current: NSError? = error as NSError
        while let problem = current {
            if problem.domain == NSCocoaErrorDomain &&
                (problem.code == NSPersistentStoreIncompatibleVersionHashError ||
                 problem.code == NSMigrationError) {
                return .compatibility
            }
            if problem.domain == NSSQLiteErrorDomain &&
                (problem.code == 11 || problem.code == 26) {
                return .corruptHistory
            }
            current = problem.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .unavailableStore
    }

    package static func openLegacySnapshot(_ snapshotURL: URL) throws
        -> (NSPersistentStoreCoordinator, NSPersistentStore) {
        // Core Data caches compiled models. A subsequent load can return a model already in use.
        guard let model = try legacyModel().copy() as? NSManagedObjectModel else {
            throw HistoryDatabaseError(.compatibility)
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
            throw HistoryDatabaseError(openCause(for: error), underlying: error)
        }
        return (reader, old)
    }
}
