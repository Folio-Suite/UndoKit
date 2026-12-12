// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

@MainActor package enum StoreMigration {
    package enum Failure: Error {
        case invalidPaths
        case conflict
        case sourceOwnerBusy
        case sourceChanged
        case fileOperation(String)
    }

    package enum Phase {
        case beforePublish, afterPublish, retiring
    }

    package static let provenanceMetadataKey = "org.foliosuite.undokit.migration.v1"

    package static func run(
        from source: URL, to destination: URL,
        convert: (URL, URL, Data) throws -> Void,
        readProvenance: (URL) async throws -> Data?,
        checkpoint: (Phase) throws -> Void
    ) async throws {
        guard source.isFileURL, destination.isFileURL else { throw Failure.invalidPaths }
        let input = canonical(source), output = canonical(destination)
        let archive = archiveURL(for: input)
        let sourcePaths = StoreFiles.artifactURLs(at: input) + [StoreFiles.ownerURL(for: input), archive]
        let destinationPaths = StoreFiles.artifactURLs(at: output) + [StoreFiles.ownerURL(for: output)]
        guard Set(sourcePaths).isDisjoint(with: destinationPaths),
              !output.path.hasPrefix(archive.path + "/") else { throw Failure.invalidPaths }
        let sourceLease = try MigrationSourceLease(input)
        defer { withExtendedLifetime(sourceLease) {} }
        // Once a destination exists, provenance decides whether a retry can resume retirement.
        if try itemType(at: output) != nil {
            try await finishPublishedMigration(from: sourceLease, to: output,
                                               readProvenance: readProvenance, checkpoint: checkpoint)
            return
        }

        try await convertAndPublish(from: sourceLease, to: output, convert: convert,
                                    readProvenance: readProvenance, checkpoint: checkpoint)
    }

    /// Resolve directory aliases without following the store's final component.
    private static func canonical(_ url: URL) -> URL {
        url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent)
    }

    private static func archiveURL(for source: URL) -> URL {
        source.appendingPathExtension("retired")
    }

    private static func finishPublishedMigration(
        from sourceLease: MigrationSourceLease, to output: URL,
        readProvenance: (URL) async throws -> Data?, checkpoint: (Phase) throws -> Void
    ) async throws {
        let input = sourceLease.source
        guard try itemType(at: output) == S_IFREG else { throw Failure.conflict }
        let before = try StoreFiles.artifactStamps(at: output)
        // Inspect before acquiring a lock file so an unrelated destination remains untouched.
        guard let receipt = try? await provenance(at: output, reading: readProvenance),
              receipt.matches(source: input, destination: output) else { throw Failure.conflict }
        try sourceLease.protectRetirement()
        let lock = try StoreFiles.acquireOwner(at: output, writable: true, creatingStore: false)
        defer { Darwin.close(lock) }
        guard try before == StoreFiles.artifactStamps(at: output) else { throw Failure.conflict }
        try receipt.retire(source: input, archive: archiveURL(for: input)) { try checkpoint(.retiring) }
    }

    private static func convertAndPublish(
        from sourceLease: MigrationSourceLease, to output: URL,
        convert: (URL, URL, Data) throws -> Void, readProvenance: (URL) async throws -> Data?,
        checkpoint: (Phase) throws -> Void
    ) async throws {
        let input = sourceLease.source
        let archive = archiveURL(for: input)
        try requireUnusedDestination(output)
        guard try itemType(at: archive) == nil else { throw Failure.conflict }
        if let kind = try itemType(at: input), kind != S_IFREG { throw Failure.conflict }
        try StoreFiles.validateExistingDatabase(at: input)
        let original = try StoreFiles.artifactStamps(at: input)
        let receipt = try MigrationProvenance(source: input, destination: output)
        let manager = FileManager.default
        let snapshot = try StoreFiles.makeOpeningSnapshot(at: input)
        defer { try? manager.removeItem(at: snapshot.directory) }
        // Stage on the destination volume so exclusive rename can publish the closed database.
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: output, create: true)
        defer { try? manager.removeItem(at: staging) }
        let converted = staging.appendingPathComponent("History.sqlite")
        try Task.checkCancellation()
        try convert(snapshot.database, converted, JSONEncoder().encode(receipt))
        // Reopen the staged file to verify registration and provenance made it to disk.
        guard try await provenance(at: converted, reading: readProvenance) == receipt,
              try StoreFiles.artifactURLs(at: converted).dropFirst().allSatisfy({ try itemType(at: $0) == nil })
        else { throw Failure.conflict }
        try sync(converted)
        try checkpoint(.beforePublish)
        // Cancellation is checked before publication. The retirement protocol handles interruption
        // after publication using the durable provenance.
        try Task.checkCancellation()
        try sourceLease.protectRetirement()
        guard original == (try StoreFiles.artifactStamps(at: input)) else { throw Failure.sourceChanged }

        let lock = try StoreFiles.acquireOwner(at: output, writable: true, creatingStore: true)
        defer { Darwin.close(lock) }
        try requireUnusedDestination(output)
        let convertedFile = try StoreFiles.identity(at: converted)
        try publish(converted, to: output)
        let published = try StoreFiles.artifactStamps(at: output)
        try checkpoint(.afterPublish)
        guard try StoreFiles.identity(at: output) == convertedFile,
              try StoreFiles.artifactStamps(at: output) == published else { throw Failure.conflict }
        try receipt.retire(source: input, archive: archive) { try checkpoint(.retiring) }
    }

    private static func provenance(
        at url: URL, reading readProvenance: (URL) async throws -> Data?
    ) async throws -> MigrationProvenance {
        guard let data = try await readProvenance(url),
              let receipt = try? JSONDecoder().decode(MigrationProvenance.self, from: data),
              receipt.isValid else { throw Failure.conflict }
        return receipt
    }

    private static func requireUnusedDestination(_ output: URL) throws {
        for artifact in StoreFiles.artifactURLs(at: output) where try itemType(at: artifact) != nil {
            throw Failure.conflict
        }
    }

    static func itemType(at url: URL) throws(Failure) -> mode_t? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
        if errno == ENOENT { return nil }
        throw fileError()
    }

    static func sync(_ url: URL) throws(Failure) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw fileError() }
        defer { Darwin.close(descriptor) }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else { throw fileError() }
    }

    static func publish(_ source: URL, to destination: URL) throws(Failure) {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw .conflict }
            throw fileError()
        }
        try sync(destination.deletingLastPathComponent())
    }

    static func fileError() -> Failure {
        .fileOperation(String(cString: strerror(errno)))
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
        owner = StoreFiles.ownerURL(for: source)
        descriptor = Darwin.open(owner.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if descriptor < 0 {
            if errno != ENOENT { throw StoreMigration.fileError() }
            return
        }
        guard try StoreMigration.itemType(at: owner) == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw StoreMigration.Failure.sourceOwnerBusy }
    }

    func protectRetirement() throws {
        if descriptor < 0 {
            descriptor = try StoreFiles.acquireOwner(at: source, writable: true, creatingStore: false)
        }
        var held = stat(), named = stat()
        // flock covers the inode. A replacement at the owner path would let another writer lock it.
        guard fstat(descriptor, &held) == 0, lstat(owner.path, &named) == 0,
              held.st_mode & S_IFMT == S_IFREG, held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
            throw StoreMigration.Failure.sourceChanged
        }
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }
}
