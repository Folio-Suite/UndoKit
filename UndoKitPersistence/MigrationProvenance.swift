// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

/// Written once into the converted store's metadata. A retry recognizes its own output
/// even if the process died before it could retire a single original file.
struct MigrationProvenance: Codable, Equatable {
    private let identifier: UUID
    private let sourceName: String
    private let relativeDestination: [String]
    private let hashes: [String: Data]

    var isValid: Bool {
        hashes[""] != nil && Set(hashes.keys).isSubset(of: StoreFiles.artifactSuffixes)
            && hashes.values.allSatisfy { $0.count == SHA256.byteCount }
    }

    @MainActor init(source: URL, destination: URL) throws {
        identifier = UUID()
        sourceName = source.lastPathComponent
        relativeDestination = Self.route(from: source, to: destination)
        hashes = try Self.fingerprints(of: source)
        guard isValid else { throw StoreMigration.Failure.conflict }
    }

    func matches(source: URL, destination: URL) -> Bool {
        source.lastPathComponent == sourceName && relativeDestination == Self.route(from: source, to: destination)
    }

    private static func route(from source: URL, to destination: URL) -> [String] {
        // Bind the handoff to these relative paths while allowing their common parent to move.
        let parent = source.deletingLastPathComponent().pathComponents
        let target = destination.pathComponents
        let shared = zip(parent, target).prefix { $0 == $1 }.count
        return Array(repeating: "..", count: parent.count - shared) + target.dropFirst(shared)
    }

    @MainActor func retire(
        source: URL, archive: URL, verifyOwnership: () throws -> Void, afterUnlinkingDatabase: () throws -> Void
    ) throws {
        try verifyOwnership()
        let pendingName = ".undokit-retiring-" + identifier.uuidString
        let finished = archive.appendingPathComponent(".undokit-retired-" + identifier.uuidString)
        let pending = archive.appendingPathComponent(pendingName)
        if try StoreMigration.itemType(at: archive) == nil {
            try createArchive(for: source, at: archive, pendingName: pendingName)
        } else if try StoreMigration.itemType(at: archive) != S_IFDIR
                    || Self.fingerprints(of: archive.appendingPathComponent(sourceName)) != hashes {
            throw StoreMigration.Failure.conflict
        }
        let active = try Self.fingerprints(of: source)
        if try StoreMigration.itemType(at: finished) == S_IFREG {
            guard active.isEmpty else { throw StoreMigration.Failure.conflict }
            return
        }
        // After the main file is gone, an interrupted retirement can leave any subset of its
        // original sidecars. A remaining main file must still have the complete original family.
        guard try StoreMigration.itemType(at: pending) == S_IFREG,
              active.allSatisfy({ hashes[$0.key] == $0.value }),
              active[""] == nil || active == hashes else { throw StoreMigration.Failure.conflict }

        // The complete byte-verified archive is durable before unlinking any active name.
        // The main file goes first so no reader can open a half-retired SQLite family.
        for suffix in StoreFiles.artifactSuffixes where active[suffix] != nil {
            try verifyOwnership()
            guard unlink(source.path + suffix) == 0 else { throw StoreMigration.fileError() }
            if suffix.isEmpty {
                try afterUnlinkingDatabase()
                guard try Self.fingerprints(of: source) == active.filter({ !$0.key.isEmpty }) else {
                    throw StoreMigration.Failure.conflict
                }
            }
        }
        try verifyOwnership()
        try StoreMigration.sync(source.deletingLastPathComponent())
        // Mark completion only after the active names have been durably removed.
        try StoreMigration.publish(pending, to: finished)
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
            guard try StoreMigration.itemType(at: original) == S_IFREG else {
                throw StoreMigration.Failure.conflict
            }
            let copy = folder.appendingPathComponent(sourceName + suffix)
            try manager.copyItem(at: original, to: copy)
            try StoreMigration.sync(copy)
        }
        guard try Self.fingerprints(of: folder.appendingPathComponent(sourceName)) == hashes else {
            throw StoreMigration.Failure.conflict
        }
        let marker = folder.appendingPathComponent(pendingName)
        try Data().write(to: marker, options: .withoutOverwriting)
        try StoreMigration.sync(marker)
        try StoreMigration.sync(folder)
        try StoreMigration.publish(folder, to: archive)
    }

    @MainActor private static func fingerprints(of url: URL) throws -> [String: Data] {
        var hashes: [String: Data] = [:]
        for suffix in StoreFiles.artifactSuffixes {
            let file = URL(fileURLWithPath: url.path + suffix)
            guard let kind = try StoreMigration.itemType(at: file) else { continue }
            guard kind == S_IFREG else { throw StoreMigration.Failure.conflict }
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
