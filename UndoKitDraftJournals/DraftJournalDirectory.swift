// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

package enum DraftJournalEntryError: Error {
    case capacity
    case compatibility
    case unreadable(any Error)
}

/// Inspects recovery evidence for a single working copy, History Scope and History Generation.
package struct DraftJournalDirectory {
    private let directory: URL
    private let workingIdentity: UUID
    private let scope: UUID
    private let generation: UUID
    private let maximumBytes: Int
    package private(set) var fields: Set<String> = []

    package static func discover(
        root: URL, workingIdentity: UUID, scope: UUID, generation: UUID, maximumBytes: Int
    ) throws -> Self {
        let directory = root.appendingPathComponent(workingIdentity.uuidString, isDirectory: true)
            .appendingPathComponent(scope.uuidString, isDirectory: true)
        var owner = Self(
            directory: directory, workingIdentity: workingIdentity, scope: scope, generation: generation,
            maximumBytes: maximumBytes)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch where isMissing(error) {
            return owner
        }
        for entry in entries {
            // Swift treats canonical equivalents as one field. Its byte-based filenames can differ.
            let field = try owner.readEntry(at: entry).field
            guard owner.fields.insert(field).inserted else { throw DraftJournalEntryError.compatibility }
        }
        return owner
    }

    package func url(for field: String) -> URL {
        directory.appendingPathComponent(Self.filename(for: field))
    }

    package func read(field: String) throws -> HistoryFieldJournal? {
        // A different spelling must never clear the admission barrier for the discovered file.
        if let index = fields.firstIndex(of: field), !fields[index].utf8.elementsEqual(field.utf8) {
            throw DraftJournalEntryError.compatibility
        }
        do {
            let journal = try readEntry(at: url(for: field))
            guard journal.field.utf8.elementsEqual(field.utf8) else { throw DraftJournalEntryError.compatibility }
            return journal
        } catch DraftJournalEntryError.unreadable(let error) where Self.isMissing(error) {
            return nil
        }
    }

    private func readEntry(at url: URL) throws -> HistoryFieldJournal {
        let bytes: Data
        do { bytes = try readBytes(at: url) } catch let error as DraftJournalEntryError {
            throw error
        } catch {
            throw DraftJournalEntryError.unreadable(error)
        }

        let journal: HistoryFieldJournal
        do { journal = try JSONDecoder().decode(HistoryFieldJournal.self, from: bytes) } catch {
            throw DraftJournalEntryError.compatibility
        }
        guard journal.format == 2, journal.scope == scope, journal.workingIdentity == workingIdentity,
            journal.generation == generation, !journal.field.isEmpty, journal.field.utf8.count <= 100,
            !journal.mapping.isEmpty, journal.mapping.utf8.count <= 256, !journal.codec.isEmpty,
            journal.version > 0, url.lastPathComponent == Self.filename(for: journal.field)
        else { throw DraftJournalEntryError.compatibility }
        return journal
    }

    private func readBytes(at url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard ((attributes[.size] as? NSNumber)?.int64Value ?? 0) <= Int64(maximumBytes) else {
            throw DraftJournalEntryError.capacity
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // The file can grow after stat. Read at most one byte past the format limit.
        var data = Data()
        while data.count < maximumBytes {
            let count = min(64 * 1024, maximumBytes - data.count)
            guard let chunk = try file.read(upToCount: count), !chunk.isEmpty else { return data }
            data.append(chunk)
        }
        if let extra = try file.read(upToCount: 1), !extra.isEmpty { throw DraftJournalEntryError.capacity }
        return data
    }

    private static func filename(for field: String) -> String {
        field.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private static func isMissing(_ error: any Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }
}
