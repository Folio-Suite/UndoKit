// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// Exclusive ownership of an inode at a History store's process-local owner path.
@MainActor package final class StoreWriterLease {
    private let store: URL
    private let createdOwner: Bool
    private var descriptor: Int32?
    private var creatingStore = false

    private init(store: URL, descriptor: Int32, createdOwner: Bool) {
        self.store = store
        self.descriptor = descriptor
        self.createdOwner = createdOwner
    }

    /// Inspect a local owner if one exists. An ownerless transfer can be validated
    /// without leaving an owner file behind.
    package static func preflight(at store: URL) throws(StoreFiles.Failure) -> StoreWriterLease? {
        let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW
        let descriptor = Darwin.open(StoreFiles.ownerURL(for: store).path, flags)
        if descriptor < 0, errno == ENOENT { return nil }
        return try lock(store: store, descriptor: descriptor, createdOwner: false)
    }

    package static func acquire(
        at store: URL, creatingStore: Bool = false, matching stamps: [String: StoreFiles.ArtifactStamp]? = nil
    ) throws(StoreFiles.Failure) -> StoreWriterLease {
        let owner = StoreFiles.ownerURL(for: store)
        let descriptor = Darwin.open(owner.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        let lease: StoreWriterLease
        if descriptor < 0, errno == EEXIST {
            guard let existing = try preflight(at: store) else { throw .busy("History owner changed; retry opening") }
            lease = existing
        } else {
            lease = try lock(store: store, descriptor: descriptor, createdOwner: true)
        }
        do throws(StoreFiles.Failure) {
            // Repeat occupancy under the lock. An intervening creator may have won.
            if creatingStore {
                for artifact in StoreFiles.artifactURLs(at: store) {
                    guard try StoreFiles.identityIfPresent(at: artifact) == nil else { throw .identityConflict }
                }
            }
            try lease.validate(matching: stamps)
            lease.creatingStore = creatingStore
            return lease
        } catch {
            try lease.abandon()
            throw error
        }
    }

    private static func lock(
        store: URL, descriptor: Int32, createdOwner: Bool
    ) throws(StoreFiles.Failure) -> StoreWriterLease {
        guard descriptor >= 0 else { throw .unavailable(nil) }
        var held = stat()
        guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            throw .unavailable(nil)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw .busy(nil)
        }
        let lease = StoreWriterLease(store: store, descriptor: descriptor, createdOwner: createdOwner)
        try lease.validate()
        return lease
    }

    package func validate(matching stamps: [String: StoreFiles.ArtifactStamp]? = nil) throws(StoreFiles.Failure) {
        try requireNamedOwner()
        if let stamps, try StoreFiles.artifactStamps(at: store) != stamps {
            throw .busy("History changed during inspection; retry opening")
        }
    }

    private func requireNamedOwner() throws(StoreFiles.Failure) {
        var held = stat(), named = stat()
        // An owner name can be replaced even though flock still protects the old inode.
        guard let descriptor, fstat(descriptor, &held) == 0,
              lstat(StoreFiles.ownerURL(for: store).path, &named) == 0,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
            throw .busy("History owner changed; retry opening")
        }
    }

    /// Refuse an opening without leaving a new owner file at an ownerless store.
    /// An existing or replaced owner file belongs to whoever owns its inode.
    package func abandon() throws(StoreFiles.Failure) {
        defer { release() }
        guard createdOwner, (try? requireNamedOwner()) != nil else { return }
        guard unlink(StoreFiles.ownerURL(for: store).path) == 0 else {
            throw .unavailable("Could not remove the owner file created during opening")
        }
    }

    package struct CreationArtifacts {
        fileprivate let lease: StoreWriterLease
        fileprivate let identities: [URL: StoreFiles.Identity]
    }

    package func captureCreationArtifacts() throws(StoreFiles.Failure) -> CreationArtifacts {
        guard creatingStore else { throw .identityConflict }
        try requireNamedOwner()
        var identities: [URL: StoreFiles.Identity] = [:]
        for artifact in StoreFiles.artifactURLs(at: store) {
            identities[artifact] = try StoreFiles.identityIfPresent(at: artifact)
        }
        return CreationArtifacts(lease: self, identities: identities)
    }

    /// SQLite can remove its sidecars during close. Refuse changes to the
    /// remaining paths and remove only files identified before registration.
    package func cleanFailedCreation(_ captured: CreationArtifacts, closeDatabase: () throws -> Void) throws {
        let artifacts = StoreFiles.artifactURLs(at: store).reversed()
        guard captured.lease === self else { throw StoreFiles.Failure.identityConflict }
        try requireNamedOwner()
        for artifact in artifacts { _ = try owns(artifact, in: captured) }

        try closeDatabase()

        try requireNamedOwner()
        for artifact in artifacts { _ = try owns(artifact, in: captured) }
        for artifact in artifacts {
            try requireNamedOwner()
            if try owns(artifact, in: captured), unlink(artifact.path) != 0 {
                throw StoreFiles.Failure.unavailable("Could not remove the creation artifact at \(artifact.path)")
            }
        }
    }

    private func owns(_ artifact: URL, in captured: CreationArtifacts) throws(StoreFiles.Failure) -> Bool {
        guard let current = try StoreFiles.identityIfPresent(at: artifact) else { return false }
        guard captured.identities[artifact] == current else { throw .unidentifiableArtifact(artifact.path) }
        return true
    }

    package func release() {
        guard let descriptor else { return }
        self.descriptor = nil
        Darwin.close(descriptor)
    }

    deinit {
        if let descriptor { Darwin.close(descriptor) }
    }
}
