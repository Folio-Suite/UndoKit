// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

package enum StoreFiles {
    package enum Failure: Error {
        case identityConflict
        case unavailable(String?)
        case busy(String?)
        case missing
        case corrupt
        case unidentifiableArtifact(String)
    }

    package struct Identity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    package struct ArtifactStamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let bytes: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
    }

    static let artifactSuffixes = ["", "-wal", "-shm", "-journal"]
    // SQLite rebuilds its shared-memory index for a snapshot. The journal files carry data.
    private static let snapshotSuffixes = ["", "-wal", "-journal"]
    private static let sqliteHeader = Data("SQLite format 3\0".utf8)

    static func ownerURL(for url: URL) -> URL {
        url.appendingPathExtension("owner")
    }

    package static func validateExistingDatabase(at url: URL) throws(Failure) {
        guard FileManager.default.fileExists(atPath: url.path) else { throw .missing }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard try handle.read(upToCount: sqliteHeader.count) == sqliteHeader else { throw Failure.corrupt }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .unavailable(String(describing: error))
        }
    }

    package static func artifactURLs(at url: URL) -> [URL] {
        [url] + artifactSuffixes.dropFirst().map { URL(fileURLWithPath: url.path + $0) }
    }

    // Check directory entries themselves, including dangling symlinks and an owner
    // that has claimed the path but has not created the database yet.
    package static func requireUnusedCopyDestination(at url: URL) throws(Failure) {
        guard url.isFileURL else { throw .identityConflict }
        for item in artifactURLs(at: url) + [ownerURL(for: url)] {
            guard try identityIfPresent(at: item) == nil else { throw .identityConflict }
        }
    }

    package static func identity(at url: URL) throws(Failure) -> Identity {
        guard let identity = try identityIfPresent(at: url) else { throw .unidentifiableArtifact(url.path) }
        return identity
    }

    static func identityIfPresent(at url: URL) throws(Failure) -> Identity? {
        var info = stat()
        if Darwin.lstat(url.path, &info) == 0 {
            return Identity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
        }
        if errno == ENOENT { return nil }
        throw .unidentifiableArtifact(url.path)
    }

    package static func artifactStamps(at url: URL) throws(Failure) -> [String: ArtifactStamp] {
        // Compare presence, inode and modification times to detect changes during a file capture.
        var stamps: [String: ArtifactStamp] = [:]
        for suffix in snapshotSuffixes {
            var info = stat()
            guard Darwin.lstat(url.path + suffix, &info) == 0 else {
                if errno == ENOENT { continue }
                throw .unavailable(nil)
            }
            stamps[suffix] = ArtifactStamp(device: UInt64(info.st_dev), inode: UInt64(info.st_ino),
                bytes: info.st_size, modifiedSeconds: info.st_mtimespec.tv_sec,
                modifiedNanoseconds: info.st_mtimespec.tv_nsec, changedSeconds: info.st_ctimespec.tv_sec,
                changedNanoseconds: info.st_ctimespec.tv_nsec)
        }
        return stamps
    }

    package struct OpeningSnapshot {
        package let directory: URL
        package let database: URL
    }

    /// Copy data and journals without copying shared-memory locks. Capture is synchronous
    /// so callers can exclude their own writes. If another writer can modify the source,
    /// reject a snapshot when an artifact changes identity, size or times during capture.
    package static func makeOpeningSnapshot(at url: URL) throws(Failure) -> OpeningSnapshot {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("UndoKit-inspection-\(UUID())")
        do {
            let before = try artifactStamps(at: url)
            guard let original = before[""] else { throw Failure.missing }
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            let destination = directory.appendingPathComponent("History.sqlite")
            for suffix in snapshotSuffixes where before[suffix] != nil {
                try manager.copyItem(at: URL(fileURLWithPath: url.path + suffix),
                                     to: URL(fileURLWithPath: destination.path + suffix))
            }
            guard before == (try artifactStamps(at: url)) else {
                throw Failure.busy("History changed during inspection capture; retry opening")
            }
            let descriptor = Darwin.open(destination.path, O_RDONLY | O_CLOEXEC)
            if descriptor >= 0 {
                defer { Darwin.close(descriptor) }
                var advice = radvisory(ra_offset: 0, ra_count: Int32(min(original.bytes, 64 * 1024 * 1024)))
                _ = fcntl(descriptor, F_RDADVISE, &advice)
                // A checkpointed WAL-mode database may arrive without its empty WAL.
                // Core Data's read-only open needs that file in the private snapshot.
                if before["-wal"] == nil, before["-journal"] == nil {
                    var header = [UInt8](repeating: 0, count: 20)
                    if pread(descriptor, &header, 20, 0) == 20,
                       header.starts(with: sqliteHeader), header[18] == 2, header[19] == 2 {
                        let wal = URL(fileURLWithPath: destination.path + "-wal")
                        try Data().write(to: wal, options: .withoutOverwriting)
                    }
                }
            }
            return OpeningSnapshot(directory: directory, database: destination)
        } catch {
            try? manager.removeItem(at: directory)
            if let failure = error as? Failure { throw failure }
            throw .unavailable(String(describing: error))
        }
    }
}
