// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation

/// How a scope is registered inside an already open physical history store.
public enum HistoryScopeOpenMode: Sendable {
    /// Register a new scope; refuse a scope with the same existing identity.
    case create
    /// Reopen a registered scope bound to the physical store's working identity.
    case existing
}

/// Whether a store session can change history or only inspect its durable records.
public enum HistoryStoreAccess: Sendable {
    /// Own the exclusive writer lock and permit scope delivery and maintenance.
    case readWrite
    /// Inspect a committed snapshot taken at opening, without changing original files.
    case readOnly
}

/// Measured on-disk history bytes and configured headroom for future writes.
public struct HistoryStoreFootprint: Equatable, Sendable {
    /// Current size of the main SQLite file, excluding its live sidecars.
    public let databaseBytes: Int64
    /// Current write-ahead log size.
    public let journalBytes: Int64
    /// Current SQLite shared-memory sidecar size.
    public let sharedMemoryBytes: Int64
    /// Closed copy size while its host capture callback is active; zero otherwise.
    public let temporaryMaintenanceBytes: Int64
    /// Conservative write reserve, capped by configured store capacity; not free disk.
    public let estimatedWorkingHeadroomBytes: Int64
    /// Sum of measured history files and the active maintenance copy.
    public var totalBytes: Int64 {
        databaseBytes + journalBytes + sharedMemoryBytes + temporaryMaintenanceBytes
    }
}

/// Read-only structural state for one registered scope. Pending recovery
/// records remain visible without invoking a host or guessing an outcome.
public struct HistoryScopeInspection: Equatable, Sendable {
    /// Registered host scope identity.
    public let scope: UUID
    /// Current continuity boundary for this scope.
    public let generation: UUID
    /// Whether scope evidence requires reconciliation before normal history use.
    public let isSuspended: Bool
    /// Transactions without a finalized accepted, rejected or cancelled outcome.
    public let pendingRecoveryCount: Int
}

/// Physical owner of a registered SQLite history store and its independent scopes.
/// The host chooses and coordinates the location. A writable session holds one
/// exclusive owner lock; readers may inspect committed records concurrently.
@MainActor public final class HistoryStore {
    @TaskLocal static var deliveringStores: Set<ObjectIdentifier> = []
    #if DEBUG
    @TaskLocal static var failInitialRegistrationSave = false
    #endif
    /// Canonical registered physical store URL; file coordination remains host-owned.
    public let url: URL
    /// Identity of the host document or app-owned data associated with this store.
    public let workingIdentity: UUID
    /// Durable physical-store registration identity; an independent copy receives a new one.
    public internal(set) var storeIdentity: UUID
    /// Session access selected at opening and fixed until closure.
    public let access: HistoryStoreAccess
    let limits: HistoryLimits
    let container: NSPersistentContainer
    var lockDescriptor: Int32
    var engines: [UUID: HistoryEngine] = [:]
    var closing = false
    var closed = false
    let activity = HistoryStoreActivity()
    var maintenance: Bool { activity.maintenance }
    var activeMaintenanceURL: URL?
    var writeFailed = false
    var inspectionDirectory: URL?
    // NSPersistentContainer owns a main-queue viewContext. All store/scoped helpers stay
    // on MainActor, so managed records are accessed here without crossing a context queue.
    // Host actors exchange immutable encoded values, never these NSManagedObject instances.
    // Apple: https://developer.apple.com/documentation/coredata/nspersistentcontainer/viewcontext
    var context: NSManagedObjectContext { container.viewContext }

    init(url: URL, workingIdentity: UUID, storeIdentity: UUID,
         access: HistoryStoreAccess, limits: HistoryLimits,
         container: NSPersistentContainer, lockDescriptor: Int32) {
        self.url = url
        self.workingIdentity = workingIdentity
        self.storeIdentity = storeIdentity
        self.access = access
        self.limits = limits
        self.container = container
        self.lockDescriptor = lockDescriptor
    }

    deinit {
        if let inspectionDirectory { try? FileManager.default.removeItem(at: inspectionDirectory) }
        if lockDescriptor >= 0 {
            flock(lockDescriptor, LOCK_UN)
            Darwin.close(lockDescriptor)
        }
    }

    /// Upgrades a closed 0.2.0 history, then retires its original files to a sibling
    /// directory named by appending ".retired" to the source filename. A retry with the
    /// same URLs and identity completes an interrupted handoff. Coordinate the document
    /// and both paths, and verify host receipts through the usual document session open.
    public static func migrate(from source: URL, to destination: URL, workingIdentity: UUID) async throws {
        try await migrate(from: source, to: destination, workingIdentity: workingIdentity, checkpoint: { _ in })
    }

    /// Opens a physical store without substituting an empty database for missing history.
    /// Existing stores are validated on an isolated copy before writable loading.
    /// Read-only sessions inspect a snapshot and never change the original database,
    /// sidecars or owner file. Reopen to inspect newer commits. The published V1
    /// format reports `migrationRequired`. Call `migrate(from:to:workingIdentity:)`
    /// to authorize its upgrade. Quiesce other writers and coordinate file replacement
    /// while opening captures the database and its journals.
    /// - Parameters:
    ///   - requestedURL: Host-coordinated file location; no fallback store is created.
    ///   - workingIdentity: Stable identity of the corresponding host data.
    ///   - mode: Explicit creation, existing open, or adoption of an independent copy.
    ///   - access: Writable ownership or inspection without command delivery.
    ///   - limits: Per-store bounds inherited by its scopes.
    /// - Returns: An open session that the host must explicitly close.
    /// - Throws: Invalid bounds, identity or owner conflict, missing/corrupt history,
    ///   unavailable storage or incompatible model. Existing data is not reset.
    public static func open(at requestedURL: URL, workingIdentity: UUID,
                            mode: HistoryOpenMode, access: HistoryStoreAccess = .readWrite,
                            limits: HistoryLimits = HistoryLimits()) async throws -> HistoryStore {
        let opening = Opening(workingIdentity: workingIdentity, mode: mode, limits: limits)
        return try await open(at: requestedURL, opening: opening, access: access, validateInspection: { _ in })
    }

    /// The inspection and the writable store must use the same registration and limits.
    struct Opening {
        let workingIdentity: UUID
        let mode: HistoryOpenMode
        let limits: HistoryLimits
    }

    static func open(
        at requestedURL: URL, opening: Opening, access: HistoryStoreAccess,
        validateInspection: @MainActor (HistoryStore) throws -> Void
    ) async throws -> HistoryStore {
        guard valid(opening.limits) else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        let url = requestedURL.standardizedFileURL.resolvingSymlinksInPath()
        try prepareOpening(at: url, mode: opening.mode, access: access)
        var descriptor = try acquireOwner(at: url, mode: opening.mode, access: access,
                                          createIfMissing: opening.mode == .create)
        let preexistingArtifacts = Set(storeArtifactURLs(at: url).filter {
            FileManager.default.fileExists(atPath: $0.path)
        })
        var owned = descriptor >= 0
        defer { if owned { flock(descriptor, LOCK_UN); Darwin.close(descriptor) } }
        var openedStore: HistoryStore?
        do {
            if opening.mode != .create {
                // A transferred file may have no local lease. Validate its identity and the host's
                // receipts before creating one, then check that the validated source is still here.
                let before = access == .readWrite && descriptor < 0 ? try openingArtifactStamps(at: url) : nil
                let inspection = try await makeValidatedInspection(at: url, opening: opening,
                                                                   validate: validateInspection)
                if access == .readOnly { return inspection }
                try await inspection.close()
                if let before {
                    descriptor = try acquireOwner(at: url, mode: opening.mode, access: access)
                    owned = true
                    guard try openingArtifactStamps(at: url) == before else {
                        throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
                    }
                }
            }
            let container = try makeContainer(at: url, readOnly: false)
            let store = HistoryStore(url: url, workingIdentity: opening.workingIdentity,
                                     storeIdentity: UUID(), access: access, limits: opening.limits,
                                     container: container, lockDescriptor: descriptor)
            openedStore = store
            owned = false
            try store.register(mode: opening.mode)
            return store
        } catch {
            if case .create = opening.mode {
                do {
                    try cleanFailedOpening(at: url, openedStore: openedStore, preexisting: preexistingArtifacts)
                } catch let cleanupError {
                    throw HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                        underlyingDescription: "Creation failed: \(error). " +
                            "Cleanup preserved artifacts: \(cleanupError)")
                }
            }
            throw error
        }
    }

    private static func safePathComponent(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value != "." && value != ".." &&
        !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }

    /// Stable Application Support placement for an app-owned history database.
    /// A host without an application identity supplies an explicit namespace.
    public static func applicationSupportURL(storeName: String, namespace: String? = nil) throws -> URL {
        let identity = namespace ?? Bundle.main.bundleIdentifier
        guard let identity, safePathComponent(identity), safePathComponent(storeName) else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                                in: .userDomainMask, appropriateFor: nil, create: false)
        return base.appendingPathComponent(identity, isDirectory: true)
            .appendingPathComponent("UndoKit", isDirectory: true)
            .appendingPathComponent(storeName + ".sqlite")
    }

}

extension HistoryStore {
    /// Registers or reopens one scope. Each scope has its own host and ordered queue.
    public func openScope(_ scope: UUID, mode: HistoryScopeOpenMode,
                          host: any HistoryHost) async throws -> HistoryEngine {
        try activity.requireMutationAdmission(in: self)
        guard engines[scope] == nil else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        let engine = HistoryEngine(store: self, scope: scope, limits: limits, host: host)
        do {
            engines[scope] = engine
            try await engine.transaction.open(mode: mode)
            return engine
        } catch {
            context.rollback()
            engines.removeValue(forKey: scope)
            throw error
        }
    }

    /// Reads committed group metadata from a reader session without a host adapter.
    public func historyPage(scope: UUID, after sequence: Int64? = nil,
                            limit: Int) throws -> [HistoryEntry] {
        guard !closed else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        guard limit > 0, limit <= limits.maxReadPage else {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        _ = try inspectScope(scope)
        let request = HistoryOperationRecord.retainedGroups(in: scope, matching:
            NSPredicate(format: "%K > %@", #keyPath(HistoryOperationRecord.sequence), NSNumber(value: sequence ?? 0)))
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryOperationRecord.sequence), ascending: true)]
        request.fetchLimit = limit
        return try context.fetch(request).map { row in
            HistoryEntry(groupID: try row.uuid(row.commandID), sequence: row.sequence,
                         kind: HistoryEntryKind(rawValue: row.kind ?? "") ?? .command,
                         sourceGroupID: row.targetGroupID.flatMap(UUID.init(uuidString:)),
                         compensationGroupID: row.compensationGroupID.flatMap(UUID.init(uuidString:)),
                         restorationOrigin: row.restorationOrigin.flatMap(UUID.init(uuidString:)),
                         memberCount: Int(row.memberCount),
                         recordedAt: row.recordedAt ?? .distantPast)
        }
    }

    /// Inspects a scope even when its unresolved transaction prevents mutation.
    public func inspectScope(_ scope: UUID) throws -> HistoryScopeInspection {
        guard !closed else { throw HistoryFailure(.busy, stage: .admission, disposition: .usable) }
        if access == .readOnly { context.refreshAllObjects() }
        let scopeRequest = HistoryScopeRecord.fetchRequest()
        scopeRequest.predicate = NSPredicate(format: "\(#keyPath(HistoryScopeRecord.key)) == %@", scope.uuidString)
        scopeRequest.fetchLimit = 1
        guard let row = try context.fetch(scopeRequest).first else {
            throw HistoryFailure(.missingHistory, stage: .admission, disposition: .usable)
        }
        let pending = HistoryOperationRecord.fetchRequest()
        pending.predicate = NSPredicate(format: "\(#keyPath(HistoryOperationRecord.scopeKey)) == %@ AND " +
            "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
            "\(#keyPath(HistoryOperationRecord.stage)) != %@ AND " +
            "\(#keyPath(HistoryOperationRecord.stage)) != %@",
            scope.uuidString, "accepted", "rejected", "cancelled")
        let generation = try row.uuid(row.generationID)
        return HistoryScopeInspection(scope: scope, generation: generation,
                                      isSuspended: row.suspended,
                                      pendingRecoveryCount: try context.count(for: pending))
    }

    /// Measures SQLite's database and live sidecars. Payloads and recovery rows
    /// reside in these files; host-owned referenced resources are excluded.
    public func physicalFootprint() -> HistoryStoreFootprint {
        let manager = FileManager.default
        func size(_ path: String) -> Int64 {
            (try? manager.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        return HistoryStoreFootprint(databaseBytes: size(url.path),
            journalBytes: size(url.path + "-wal"),
            sharedMemoryBytes: size(url.path + "-shm"),
            temporaryMaintenanceBytes: activeMaintenanceURL.map { size($0.path) } ?? 0,
            estimatedWorkingHeadroomBytes: min(limits.maxStoreBytes,
                                                Int64(limits.maxPayloadBytes) * 4 + 1_048_576))
    }

    func noteWriteFailure() {
        guard !writeFailed else { return }
        writeFailed = true
        for engine in engines.values {
            engine.transaction.updateSnapshot()
        }
    }

    /// Gives the host a coherent closed SQLite copy while admission is stopped
    /// across every scope. The host captures matching domain state and resources
    /// in `capture` before the boundary is released.
    /// - Parameters:
    ///   - destination: A new file path; an existing file is never replaced.
    ///   - capture: Host capture performed while all store admissions remain fenced.
    /// - Throws: Busy/reentrant/failed store, unresolved evidence, insufficient capacity,
    ///   cancellation while draining, copy failure, or the host callback's error.
    /// A failed callback leaves the completed copy at the destination for the host
    /// to manage. Cancellation after capture starts is cooperatively host-owned.
    /// The admission fence is released on every exit; source history stays intact.
    public func withCoordinatedCopy(
        to destination: URL,
        capture: @MainActor (URL) async throws -> Void
    ) async throws {
        try await activity.withMaintenance(in: self) {
            try copyIdle(to: destination)
            activeMaintenanceURL = destination
            defer { activeMaintenanceURL = nil }
            try await capture(destination)
        }
    }

    /// Convenience for a host that already holds its own matching capture fence.
    public func copy(to destination: URL) async throws {
        try await withCoordinatedCopy(to: destination) { _ in }
    }

    /// Stops all scope admission, waits for delivered work, then releases the owner.
    public func close() async throws {
        guard !closed else { return }
        try activity.requireClosureAdmission(in: self)
        closing = true
        let activeEngines = Array(engines.values)
        for engine in activeEngines { engine.beginClosing() }
        for engine in activeEngines { try await engine.close() }
        do {
            if access == .readWrite { try context.save() }
            let coordinator = container.persistentStoreCoordinator
            for persistentStore in coordinator.persistentStores { try coordinator.remove(persistentStore) }
        } catch {
            if access == .readWrite { context.rollback(); noteWriteFailure() }
            throw HistoryFailure(.storage, stage: .finalization, disposition: .suspended,
                                 underlyingDescription: String(describing: error))
        }
        if lockDescriptor >= 0 { flock(lockDescriptor, LOCK_UN); Darwin.close(lockDescriptor); lockDescriptor = -1 }
        closed = true
        if let inspectionDirectory {
            try? FileManager.default.removeItem(at: inspectionDirectory)
            self.inspectionDirectory = nil
        }
    }
}
