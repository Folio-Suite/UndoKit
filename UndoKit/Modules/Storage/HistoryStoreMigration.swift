// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation

enum HistoryMigrationCheckpoint {
    case converting, beforePublish, afterPublish, retiring
}

extension HistoryStore {
    static func migrate(
        from source: URL, to destination: URL, workingIdentity: UUID,
        checkpoint: (HistoryMigrationCheckpoint) throws -> Void
    ) async throws {
        guard source.isFileURL, destination.isFileURL else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        // Resolve directory aliases, but never follow a final symlink to someone else's store.
        func canonical(_ url: URL) -> URL {
            url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent)
        }
        let input = canonical(source), output = canonical(destination)
        let ownerURL = input.appendingPathExtension("owner")
        let archive = input.appendingPathExtension("retired")
        guard Set(storeArtifactURLs(at: input) + [ownerURL, archive])
            .isDisjoint(with: storeArtifactURLs(at: output) + [output.appendingPathExtension("owner")]),
              !output.path.hasPrefix(archive.path + "/") else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        let sourceLease = try MigrationSourceLease(input)
        defer { withExtendedLifetime(sourceLease) {} }
        if try migrationItemType(at: output) != nil {
            try await finishPublishedMigration(from: sourceLease, to: output, archive: archive,
                                               workingIdentity: workingIdentity, checkpoint: checkpoint)
            return
        }

        try await convertAndPublish(from: sourceLease, to: output, archive: archive,
                                    workingIdentity: workingIdentity, checkpoint: checkpoint)
    }

    private static func finishPublishedMigration(
        from sourceLease: MigrationSourceLease, to output: URL, archive: URL, workingIdentity: UUID,
        checkpoint: (HistoryMigrationCheckpoint) throws -> Void
    ) async throws {
        let input = sourceLease.source
        guard try migrationItemType(at: output) == S_IFREG else { throw migrationConflict() }
        let before = try openingArtifactStamps(at: output)
        // Inspect before acquiring a lock file so an unrelated destination remains untouched.
        let receipt: HistoryMigrationProvenance
        do {
            receipt = try await migrationProvenance(at: output, workingIdentity: workingIdentity)
        } catch {
            throw migrationConflict()
        }
        guard receipt.matches(source: input, destination: output) else { throw migrationConflict() }
        try sourceLease.protectRetirement()
        let lock = try acquireOwner(at: output, mode: .existing, access: .readWrite)
        defer { Darwin.close(lock) }
        guard try before == openingArtifactStamps(at: output) else { throw migrationConflict() }
        try receipt.retire(source: input, archive: archive, checkpoint: checkpoint)
    }

    private static func convertAndPublish(
        from sourceLease: MigrationSourceLease, to output: URL, archive: URL, workingIdentity: UUID,
        checkpoint: (HistoryMigrationCheckpoint) throws -> Void
    ) async throws {
        let input = sourceLease.source
        try requireUnusedMigrationDestination(output)
        guard try migrationItemType(at: archive) == nil else { throw migrationConflict() }
        if let kind = try migrationItemType(at: input), kind != S_IFREG { throw migrationConflict() }
        try prepareOpening(at: input, mode: .existing, access: .readOnly)
        let original = try openingArtifactStamps(at: input)
        let receipt = try HistoryMigrationProvenance(source: input, destination: output)
        let manager = FileManager.default
        let snapshot = try makeOpeningSnapshot(at: input)
        defer { try? manager.removeItem(at: snapshot) }
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: output, create: true)
        defer { try? manager.removeItem(at: staging) }
        let converted = staging.appendingPathComponent("History.sqlite")
        try Task.checkCancellation()
        try convertV1(from: snapshot.appendingPathComponent("History.sqlite"), to: converted,
                      workingIdentity: workingIdentity, provenance: JSONEncoder().encode(receipt)) {
            try checkpoint(.converting)
        }
        guard try await migrationProvenance(at: converted, workingIdentity: workingIdentity) == receipt,
              try storeArtifactURLs(at: converted).dropFirst().allSatisfy({ try migrationItemType(at: $0) == nil })
        else { throw migrationConflict() }
        try syncMigrationItem(converted)
        try checkpoint(.beforePublish)
        try Task.checkCancellation()
        try sourceLease.protectRetirement()
        guard original == (try openingArtifactStamps(at: input)) else {
            throw HistoryFailure(.busy, stage: .finalization, disposition: .usable)
        }

        let lock = try acquireOwner(at: output, mode: .create, access: .readWrite)
        defer { Darwin.close(lock) }
        try requireUnusedMigrationDestination(output)
        let convertedFile = try fileIdentity(at: converted)
        try publishMigrationItem(converted, to: output)
        let published = try openingArtifactStamps(at: output)
        try checkpoint(.afterPublish)
        guard try fileIdentity(at: output) == convertedFile,
              try openingArtifactStamps(at: output) == published else { throw migrationConflict() }
        try receipt.retire(source: input, archive: archive, checkpoint: checkpoint)
    }

    private static func migrationProvenance(
        at url: URL, workingIdentity: UUID
    ) async throws -> HistoryMigrationProvenance {
        let proof = try await open(at: url, workingIdentity: workingIdentity, mode: .existing, access: .readOnly)
        let coordinator = proof.container.persistentStoreCoordinator
        let data = coordinator.persistentStores.first.flatMap {
            coordinator.metadata(for: $0)[HistoryMigrationProvenance.metadataKey] as? Data
        }
        try await proof.close()
        guard let data,
              let receipt = try? JSONDecoder().decode(HistoryMigrationProvenance.self, from: data),
              receipt.isValid else { throw migrationConflict() }
        return receipt
    }

    private static func requireUnusedMigrationDestination(_ output: URL) throws {
        for artifact in storeArtifactURLs(at: output) where try migrationItemType(at: artifact) != nil {
            throw migrationConflict()
        }
    }

    static func migrationItemType(at url: URL) throws -> mode_t? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
        if errno == ENOENT { return nil }
        throw migrationFileError()
    }

    static func syncMigrationItem(_ url: URL) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw migrationFileError() }
        defer { Darwin.close(descriptor) }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw migrationFileError() }
    }

    static func publishMigrationItem(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw migrationConflict() }
            throw migrationFileError()
        }
        try syncMigrationItem(destination.deletingLastPathComponent())
    }

    static func migrationConflict() -> HistoryFailure {
        HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
    }

    static func migrationFileError() -> HistoryFailure {
        HistoryFailure(.unavailableStore, stage: .finalization, disposition: .usable,
                       underlyingDescription: String(cString: strerror(errno)))
    }
}

/// An iCloud copy can arrive without the process-local owner file. Preserve that
/// layout through preflight, then fence cooperating writers before publication.
@MainActor private final class MigrationSourceLease {
    let source: URL
    private let owner: URL
    private var descriptor: Int32

    init(_ source: URL) throws {
        self.source = source
        owner = source.appendingPathExtension("owner")
        descriptor = Darwin.open(owner.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if descriptor < 0 {
            if errno != ENOENT { throw HistoryStore.migrationFileError() }
            return
        }
        guard try HistoryStore.migrationItemType(at: owner) == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
    }

    func protectRetirement() throws {
        if descriptor < 0 {
            descriptor = try HistoryStore.acquireOwner(at: source, mode: .existing, access: .readWrite)
        }
        var held = stat(), named = stat()
        guard fstat(descriptor, &held) == 0, lstat(owner.path, &named) == 0,
              held.st_mode & S_IFMT == S_IFREG, held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
            throw HistoryFailure(.busy, stage: .finalization, disposition: .usable)
        }
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }
}
