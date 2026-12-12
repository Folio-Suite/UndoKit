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
    static func acquireOwner(at url: URL, mode: HistoryOpenMode, access: HistoryStoreAccess,
                             createIfMissing: Bool = true) throws -> Int32 {
        try withFileErrors {
            try StoreFiles.acquireOwner(at: url, writable: access == .readWrite,
                                        creatingStore: mode == .create, createIfMissing: createIfMissing)
        }
    }

    static func cleanFailedOpening(at url: URL, openedStore: HistoryStore?, preexisting: Set<URL>) throws {
        if let openedStore {
            try openedStore.removeFailedCreationArtifacts(preexisting: preexisting)
        } else {
            try removeCreatedArtifacts(at: url, preexisting: preexisting)
        }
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

    typealias FileIdentity = StoreFiles.Identity

    static func storeArtifactURLs(at url: URL) -> [URL] {
        StoreFiles.artifactURLs(at: url)
    }

    static func fileIdentity(at url: URL) throws -> FileIdentity {
        do {
            return try StoreFiles.identity(at: url)
        } catch let failure as StoreFiles.Failure {
            throw failure.historyFailure
        }
    }

    static func removeCreatedArtifacts(at url: URL, preexisting: Set<URL>,
                                       expected: [URL: FileIdentity]? = nil) throws {
        let manager = FileManager.default
        let candidates = storeArtifactURLs(at: url).filter { !preexisting.contains($0) }
        // Check the whole family before deleting anything. A replaced artifact may belong to another owner.
        let identities = try expected ?? Dictionary(uniqueKeysWithValues: candidates.compactMap { candidate in
            manager.fileExists(atPath: candidate.path)
                ? (candidate, try fileIdentity(at: candidate)) : nil
        })
        for candidate in candidates where manager.fileExists(atPath: candidate.path) {
            guard identities[candidate] == (try fileIdentity(at: candidate)) else {
                throw HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                                     underlyingDescription: "History artifact changed: \(candidate.path)")
            }
        }
        for candidate in candidates.reversed() where manager.fileExists(atPath: candidate.path) {
            try manager.removeItem(at: candidate)
        }
    }

    func removeFailedCreationArtifacts(preexisting: Set<URL>) throws {
        // Capture identities before Core Data closes and potentially removes its sidecars.
        let candidates = Self.storeArtifactURLs(at: url).filter { !preexisting.contains($0) }
        let identities = try Dictionary(uniqueKeysWithValues: candidates.compactMap { candidate in
            FileManager.default.fileExists(atPath: candidate.path)
                ? (candidate, try Self.fileIdentity(at: candidate)) : nil
        })
        context.rollback()
        try database.close()
        try Self.removeCreatedArtifacts(at: url, preexisting: preexisting, expected: identities)
    }

    static func openingArtifactStamps(at url: URL) throws -> [String: StoreFiles.ArtifactStamp] {
        try withFileErrors {
            try StoreFiles.artifactStamps(at: url)
        }
    }

    private static func withFileErrors<Value>(_ operation: () throws -> Value) throws -> Value {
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
                database: database, lockDescriptor: -1)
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

    func copyIdle(to destination: URL, allowingUnresolved: Bool = false) throws {
        // A quarantine copy preserves unresolved evidence before an explicit generation reset.
        guard access == .readWrite, !closed, !closing,
              engines.values.allSatisfy({ engine in
                  !engine.transaction.isActive &&
                  (allowingUnresolved || !engine.snapshot.isSuspended)
              }) else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        guard Self.storeArtifactURLs(at: destination).allSatisfy({
            !FileManager.default.fileExists(atPath: $0.path)
        }) else {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        // Scopes without a live engine can still have durable recovery evidence.
        let pending = HistoryOperationRecord.pending()
        pending.fetchLimit = 1
        guard try allowingUnresolved || context.fetch(pending).isEmpty else {
            throw HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)
        }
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
            do { try Self.removeCreatedArtifacts(at: destination, preexisting: []) } catch let cleanupError {
                throw HistoryFailure(.storage, stage: .finalization, disposition: .usable,
                    underlyingDescription: "Copy failed: \(error). Destination cleanup failed: \(cleanupError)")
            }
            throw HistoryFailure(.storage, stage: .finalization, disposition: .usable,
                                 underlyingDescription: String(describing: error))
        }
    }
}
