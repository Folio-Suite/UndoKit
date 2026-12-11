// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

/// Written once into the converted store's metadata. A retry recognizes its own output
/// even if the process died before it could retire a single original file.
struct HistoryMigrationProvenance: Codable, Equatable {
    static let metadataKey = "org.foliosuite.undokit.migration.v1"
    private static let suffixes = ["", "-wal", "-shm", "-journal"]
    private let identifier: UUID
    private let sourceName: String
    private let relativeDestination: [String]
    private let hashes: [String: Data]

    var isValid: Bool {
        hashes[""] != nil && Set(hashes.keys).isSubset(of: Self.suffixes)
            && hashes.values.allSatisfy { $0.count == SHA256.byteCount }
    }

    @MainActor init(source: URL, destination: URL) throws {
        identifier = UUID()
        sourceName = source.lastPathComponent
        relativeDestination = Self.route(from: source, to: destination)
        hashes = try Self.fingerprints(of: source)
        guard isValid else { throw HistoryStore.migrationConflict() }
    }

    func matches(source: URL, destination: URL) -> Bool {
        source.lastPathComponent == sourceName && relativeDestination == Self.route(from: source, to: destination)
    }

    private static func route(from source: URL, to destination: URL) -> [String] {
        let parent = source.deletingLastPathComponent().pathComponents
        let target = destination.pathComponents
        let shared = zip(parent, target).prefix { $0 == $1 }.count
        return Array(repeating: "..", count: parent.count - shared) + target.dropFirst(shared)
    }

    @MainActor func retire(source: URL, archive: URL, checkpoint: (HistoryMigrationCheckpoint) throws -> Void) throws {
        let pendingName = ".undokit-retiring-" + identifier.uuidString
        let finished = archive.appendingPathComponent(".undokit-retired-" + identifier.uuidString)
        let pending = archive.appendingPathComponent(pendingName)
        if try HistoryStore.migrationItemType(at: archive) == nil {
            try createArchive(for: source, at: archive, pendingName: pendingName)
        } else if try HistoryStore.migrationItemType(at: archive) != S_IFDIR
                    || Self.fingerprints(of: archive.appendingPathComponent(sourceName)) != hashes {
            throw HistoryStore.migrationConflict()
        }
        let active = try Self.fingerprints(of: source)
        if try HistoryStore.migrationItemType(at: finished) == S_IFREG {
            guard active.isEmpty else { throw HistoryStore.migrationConflict() }
            return
        }
        guard try HistoryStore.migrationItemType(at: pending) == S_IFREG,
              active.allSatisfy({ hashes[$0.key] == $0.value }),
              active[""] == nil || active == hashes else { throw HistoryStore.migrationConflict() }

        // The complete byte-verified archive is durable before unlinking any active name.
        // The main file goes first so no reader can open a half-retired SQLite family.
        for suffix in Self.suffixes where active[suffix] != nil {
            guard unlink(source.path + suffix) == 0 else { throw HistoryStore.migrationFileError() }
            if suffix.isEmpty {
                try checkpoint(.retiring)
                guard try Self.fingerprints(of: source) == active.filter({ !$0.key.isEmpty }) else {
                    throw HistoryStore.migrationConflict()
                }
            }
        }
        try HistoryStore.syncMigrationItem(source.deletingLastPathComponent())
        try HistoryStore.publishMigrationItem(pending, to: finished)
    }

    @MainActor private func createArchive(for source: URL, at archive: URL, pendingName: String) throws {
        let manager = FileManager.default
        let scratch = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: archive, create: true)
        defer { try? manager.removeItem(at: scratch) }
        let folder = scratch.appendingPathComponent("Original", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        for suffix in hashes.keys {
            let original = URL(fileURLWithPath: source.path + suffix)
            guard try HistoryStore.migrationItemType(at: original) == S_IFREG else {
                throw HistoryStore.migrationConflict()
            }
            let copy = folder.appendingPathComponent(sourceName + suffix)
            try manager.copyItem(at: original, to: copy)
            try HistoryStore.syncMigrationItem(copy)
        }
        guard try Self.fingerprints(of: folder.appendingPathComponent(sourceName)) == hashes else {
            throw HistoryStore.migrationConflict()
        }
        let marker = folder.appendingPathComponent(pendingName)
        try Data().write(to: marker, options: .withoutOverwriting)
        try HistoryStore.syncMigrationItem(marker)
        try HistoryStore.syncMigrationItem(folder)
        try HistoryStore.publishMigrationItem(folder, to: archive)
    }

    @MainActor private static func fingerprints(of url: URL) throws -> [String: Data] {
        var hashes: [String: Data] = [:]
        for suffix in suffixes {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard let kind = try HistoryStore.migrationItemType(at: file) else { continue }
            guard kind == S_IFREG else { throw HistoryStore.migrationConflict() }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                hash.update(data: bytes)
            }
            hashes[suffix] = Data(hash.finalize())
        }
        return hashes
    }
}
