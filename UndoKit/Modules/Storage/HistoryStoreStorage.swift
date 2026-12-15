// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
internal import UndoKitPersistence

extension StoreFiles.Failure {
    var historyFailure: HistoryFailure {
        switch self {
        case .identityConflict:
            HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        case .unavailable(let description):
            HistoryFailure(.unavailableStore, stage: .admission, disposition: .usable,
                           underlyingDescription: description)
        case .busy(let description):
            HistoryFailure(.busy, stage: .admission, disposition: .usable, underlyingDescription: description)
        case .missing:
            HistoryFailure(.missingHistory, stage: .admission, disposition: .usable)
        case .corrupt:
            HistoryFailure(.corruptHistory, stage: .admission, disposition: .usable)
        case .unidentifiableArtifact(let path):
            HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                           underlyingDescription: "Cannot identify history artifact at \(path)")
        }
    }
}

extension HistoryStore {
    #if DEBUG
    @TaskLocal static var failCopyAfterCreation = false
    #endif
    static func acquireWriter(
        at url: URL, opening: Opening, validateInspection: @MainActor (HistoryStore) throws -> Void
    ) async throws -> StoreWriterLease {
        if opening.mode == .create {
            return try withFileErrors { try StoreWriterLease.acquire(at: url, creatingStore: true) }
        }
        let preflight = try withFileErrors { try StoreWriterLease.preflight(at: url) }
        let stamps = try withFileErrors { try StoreFiles.artifactStamps(at: url) }
        let inspection = try await makeValidatedInspection(at: url, opening: opening, validate: validateInspection)
        try await inspection.close()
        return try withFileErrors {
            // An ownerless transfer acquires its owner only after inspection succeeds.
            if let preflight {
                try preflight.validate(matching: stamps)
                return preflight
            }
            return try StoreWriterLease.acquire(at: url, matching: stamps)
        }
    }

    static func openWritable(at url: URL, opening: Opening, lease: StoreWriterLease) throws -> HistoryStore {
        try withFileErrors { try lease.validate() }
        let database = try openDatabase(at: url, readOnly: false)
        let store = HistoryStore(url: url, workingIdentity: opening.workingIdentity,
            storeIdentity: UUID(), access: .readWrite, limits: opening.limits, database: database)
        let created = try opening.mode == .create ? withFileErrors { try lease.captureCreationArtifacts() } : nil
        do {
            try store.register(mode: opening.mode)
        } catch {
            do {
                database.context.rollback()
                if let created {
                    try lease.cleanFailedCreation(created) { try database.close() }
                } else {
                    try database.close()
                }
            } catch let cleanupError {
                throw HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                    underlyingDescription: "Registration failed: \(error). " +
                        "Cleanup preserved artifacts: \(cleanupError)")
            }
            throw error
        }
        return store
    }

    static func prepareOpening(at url: URL, mode: HistoryOpenMode, access: HistoryStoreAccess) throws {
        switch mode {
        case .create:
            let manager = FileManager.default
            guard access == .readWrite, !manager.fileExists(atPath: url.path) else {
                throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
            }
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        case .existing, .independentCopy:
            try withFileErrors {
                try StoreFiles.validateExistingDatabase(at: url)
            }
            if case .independentCopy = mode, access != .readWrite {
                throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
            }
        }
    }

    static func storeArtifactURLs(at url: URL) -> [URL] {
        StoreFiles.artifactURLs(at: url)
    }

    private static func removeFailedCopyArtifacts(at url: URL) throws {
        let manager = FileManager.default
        let candidates = storeArtifactURLs(at: url)
        // Check the whole family before deleting anything. A replaced artifact may belong to another owner.
        let identities = try Dictionary(uniqueKeysWithValues: candidates.compactMap { candidate in
            manager.fileExists(atPath: candidate.path)
                ? (candidate, try withFileErrors { try StoreFiles.identity(at: candidate) }) : nil
        })
        for candidate in candidates where manager.fileExists(atPath: candidate.path) {
            guard identities[candidate] == (try withFileErrors { try StoreFiles.identity(at: candidate) }) else {
                throw HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                                     underlyingDescription: "History artifact changed: \(candidate.path)")
            }
        }
        for candidate in candidates.reversed() where manager.fileExists(atPath: candidate.path) {
            try manager.removeItem(at: candidate)
        }
    }

    static func withFileErrors<Value>(_ operation: () throws -> Value) throws -> Value {
        do {
            return try operation()
        } catch let failure as StoreFiles.Failure {
            throw failure.historyFailure
        }
    }

    static func makeValidatedInspection(
        at url: URL, opening: Opening,
        validate: @MainActor (HistoryStore) throws -> Void
    ) async throws -> HistoryStore {
        let snapshot = try withFileErrors { try StoreFiles.makeOpeningSnapshot(at: url) }
        do {
            let database = try openDatabase(at: snapshot.database, readOnly: true)
            // Keep the canonical URL as the public identity. The coordinator reads the private files.
            let inspection = HistoryStore(url: url, workingIdentity: opening.workingIdentity,
                storeIdentity: UUID(), access: .readOnly, limits: opening.limits,
                database: database)
            inspection.inspectionDirectory = snapshot.directory
            do {
                try inspection.validateRegistration(mode: opening.mode)
                try validate(inspection)
            } catch {
                try await inspection.close()
                throw error
            }
            return inspection
        } catch {
            try? FileManager.default.removeItem(at: snapshot.directory)
            throw error
        }
    }

    static func valid(_ limits: HistoryLimits) -> Bool {
        limits.maxPayloadBytes > 0 && limits.maxPayloadBytes <= 64 * 1024 * 1024 &&
        limits.maxMembers > 0 && limits.maxMembers <= 1_000 &&
        limits.maxQueueDepth > 0 && limits.maxQueueDepth <= 1_024 &&
        limits.maxStoreBytes > 0 && limits.maxStoreBytes <= 4 * 1024 * 1024 * 1024 * 1024 &&
        limits.maxUndoGroups > 0 && limits.maxUndoGroups <= 100_000 &&
        limits.maxReadPage > 0 && limits.maxReadPage <= 1_000 &&
        limits.maxRecoveryPlans > 0 && limits.maxRecoveryPlans <= 1_024
    }

    func captureIdleCopy(to destination: URL, capture: @MainActor (URL) throws -> Void) throws {
        try activity.withIdleMaintenance(in: self) {
            // A detached scope can have an outstanding Draft Journal outside SQLite.
            // Every persisted scope needs its live owner to certify native readiness.
            guard try context.count(for: HistoryScopeRecord.fetchRequest()) == engines.count else {
                throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
            }
            try requireIdleForCopy(allowingUnresolved: false)
            try Self.withFileErrors { try StoreFiles.requireUnusedCopyDestination(at: destination) }
            // Write history last so a failed host write leaves no completed copy.
            try capture(destination)
            // A host operation can occupy an artifact even under exclusive coordination.
            try Self.withFileErrors { try StoreFiles.requireUnusedCopyDestination(at: destination) }
            try writeClosedCopy(to: destination)
        }
    }

    func copyIdle(to destination: URL, allowingUnresolved: Bool = false) throws {
        try requireIdleForCopy(allowingUnresolved: allowingUnresolved)
        guard Self.storeArtifactURLs(at: destination).allSatisfy({
            !FileManager.default.fileExists(atPath: $0.path)
        }) else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        try writeClosedCopy(to: destination)
    }

    private func requireIdleForCopy(allowingUnresolved: Bool) throws {
        // A quarantine copy preserves unresolved evidence before an explicit generation reset.
        guard access == .readWrite, !closed, !closing,
              engines.values.allSatisfy({ engine in
                  !engine.transaction.isActive &&
                  (allowingUnresolved || !engine.snapshot.isSuspended)
              }) else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        // Scopes without a live engine can still have durable recovery evidence.
        let pending = HistoryOperationRecord.pending()
        pending.fetchLimit = 1
        guard try allowingUnresolved || context.fetch(pending).isEmpty else {
            throw HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)
        }
    }

    private func writeClosedCopy(to destination: URL) throws {
        // The store budget must accommodate both the live family and an estimated full copy.
        let footprint = physicalFootprint()
        guard footprint.totalBytes <= limits.maxStoreBytes / 2 else {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable,
                                 underlyingDescription: "Insufficient configured headroom for a full store copy")
        }
        if let available = try? destination.deletingLastPathComponent().resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage,
           available < footprint.totalBytes + footprint.estimatedWorkingHeadroomBytes {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable,
                                 underlyingDescription: "Insufficient filesystem space for a full store copy")
        }
        do { try context.save() } catch {
            context.rollback()
            noteWriteFailure()
            throw error
        }
        do {
            try database.createClosedCopy(at: destination) {
                #if DEBUG
                if Self.failCopyAfterCreation { throw CocoaError(.fileWriteOutOfSpace) }
                #endif
            }
        } catch {
            // Never offer an incomplete destination. Preserve the live source and
            // remove every owned destination artifact, including SQLite journals.
            do { try Self.removeFailedCopyArtifacts(at: destination) } catch let cleanupError {
                throw HistoryFailure(.storage, stage: .finalization, disposition: .usable,
                    underlyingDescription: "Copy failed: \(error). Destination cleanup failed: \(cleanupError)")
            }
            throw HistoryFailure(.storage, stage: .finalization, disposition: .usable,
                                 underlyingDescription: String(describing: error))
        }
    }
}
