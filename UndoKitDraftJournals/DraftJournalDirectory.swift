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

    @MainActor package func bind<Value>(
        _ mapping: DraftFieldMapping, maxPayloadBytes: Int, maxMembers: Int, decode: (Data) throws -> Value
    ) throws -> (handle: DraftJournalField, restored: RestoredDraft<Value>?) {
        guard Self.validDeclaration(
            field: mapping.field, mapping: mapping.mapping, codec: mapping.codec, version: mapping.version)
        else { throw DraftJournalEntryError.compatibility }
        let restored: RestoredDraft<Value>?
        if let journal = try read(field: mapping.field) {
            guard journal.mapping == mapping.mapping, journal.codec == mapping.codec,
                journal.configuration == mapping.configuration, journal.version == mapping.version
            else { throw DraftJournalEntryError.compatibility }
            try DraftJournalField.validatePayloads(
                journal, maxPayloadBytes: maxPayloadBytes, maxMembers: maxMembers)
            restored = RestoredDraft(
                journal: journal, base: try decode(journal.base), proposed: try decode(journal.proposed))
        } else {
            restored = nil
        }
        let handle = DraftJournalField(
            url: url(for: mapping.field), workingIdentity: workingIdentity, scope: scope, generation: generation,
            mapping: mapping, maximumBytes: maximumBytes, maxPayloadBytes: maxPayloadBytes, maxMembers: maxMembers)
        return (handle, restored)
    }

    private func url(for field: String) -> URL {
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
            journal.generation == generation,
            Self.validDeclaration(
                field: journal.field, mapping: journal.mapping, codec: journal.codec, version: journal.version),
            url.lastPathComponent == Self.filename(for: journal.field)
        else { throw DraftJournalEntryError.compatibility }
        return journal
    }

    private func readBytes(at url: URL) throws -> Data {
        let attributes = try Self.regularFileAttributes(at: url)
        guard ((attributes[.size] as? NSNumber)?.int64Value ?? 0) <= Int64(maximumBytes) else {
            throw DraftJournalEntryError.capacity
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

    private static func validDeclaration(field: String, mapping: String, codec: String, version: Int) -> Bool {
        !field.isEmpty && field.utf8.count <= 100 && !mapping.isEmpty && mapping.utf8.count <= 256
            && !codec.isEmpty && version > 0
    }

    fileprivate static func isMissing(_ error: any Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }

    fileprivate static func regularFileAttributes(at url: URL) throws -> [FileAttributeKey: Any] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
        }
        return attributes
    }
}

package struct DraftFieldMapping {
    let field: String
    let mapping: String
    let codec: String
    let configuration: Data
    let version: Int

    package init(field: String, mapping: String, codec: String, configuration: Data, version: Int) {
        self.field = field
        self.mapping = mapping
        self.codec = codec
        self.configuration = configuration
        self.version = version
    }
}

package struct RestoredDraft<Value> {
    package let journal: HistoryFieldJournal
    package let base: Value
    package let proposed: Value
}

package struct DraftCapture {
    let base: Data
    let revision: Data
    let proposed: Data
    let composing: Bool
    let prepared: HistoryPreparedEvidence.Command?
    let rejected: Bool

    package init(
        base: Data, revision: Data, proposed: Data, composing: Bool,
        prepared: HistoryPreparedEvidence.Command?, rejected: Bool
    ) {
        self.base = base
        self.revision = revision
        self.proposed = proposed
        self.composing = composing
        self.prepared = prepared
        self.rejected = rejected
    }
}

/// Mutation authority for one compatible field in one History Generation.
@MainActor package final class DraftJournalField {
    private let url: URL
    private let workingIdentity: UUID
    private let scope: UUID
    private let generation: UUID
    private let mapping: DraftFieldMapping
    private let maximumBytes: Int
    private let maxPayloadBytes: Int
    private let maxMembers: Int
    private var retired = false

    fileprivate init(
        url: URL, workingIdentity: UUID, scope: UUID, generation: UUID,
        mapping: DraftFieldMapping,
        maximumBytes: Int, maxPayloadBytes: Int, maxMembers: Int
    ) {
        self.url = url
        self.workingIdentity = workingIdentity
        self.scope = scope
        self.generation = generation
        self.mapping = mapping
        self.maximumBytes = maximumBytes
        self.maxPayloadBytes = maxPayloadBytes
        self.maxMembers = maxMembers
    }

    package func capture(_ draft: DraftCapture) throws {
        guard !retired else { throw DraftJournalEntryError.compatibility }
        let journal = HistoryFieldJournal(
            format: 2, scope: scope, workingIdentity: workingIdentity, generation: generation,
            field: mapping.field, mapping: mapping.mapping, codec: mapping.codec,
            configuration: mapping.configuration, version: mapping.version,
            base: draft.base, revision: draft.revision, proposed: draft.proposed, composing: draft.composing,
            prepared: draft.prepared, rejected: draft.rejected)
        try Self.validatePayloads(journal, maxPayloadBytes: maxPayloadBytes, maxMembers: maxMembers)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(journal)
        guard encoded.count <= maximumBytes else { throw DraftJournalEntryError.capacity }
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.write(to: url, options: options)
        } catch {
            throw DraftJournalEntryError.unreadable(error)
        }
    }

    package func remove() throws {
        guard !retired else { throw DraftJournalEntryError.compatibility }
        do {
            _ = try DraftJournalDirectory.regularFileAttributes(at: url)
            // A directory can replace the file after stat. Unlink only the named entry.
            try url.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw CocoaError(.fileWriteInvalidFileName) }
                if unlink(path) == 0 { return }
                let code = errno
                if code == ENOENT { return }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        } catch where DraftJournalDirectory.isMissing(error) {
            return
        } catch {
            throw DraftJournalEntryError.unreadable(error)
        }
    }

    package func retire() { retired = true }

    fileprivate static func validatePayloads(
        _ journal: HistoryFieldJournal, maxPayloadBytes: Int, maxMembers: Int
    ) throws {
        guard journal.base.count <= maxPayloadBytes, journal.revision.count <= maxPayloadBytes,
            journal.proposed.count <= maxPayloadBytes
        else { throw DraftJournalEntryError.capacity }
        guard let prepared = journal.prepared else { return }
        let presentationBytes = prepared.presentation?.data.count ?? 0
        guard !prepared.members.isEmpty, prepared.members.count <= maxMembers, presentationBytes <= maxPayloadBytes,
            prepared.fingerprint.count <= maxPayloadBytes - presentationBytes
        else { throw DraftJournalEntryError.capacity }
        var remaining = maxPayloadBytes - presentationBytes - prepared.fingerprint.count
        for member in prepared.members {
            guard member.payload.data.count <= remaining else { throw DraftJournalEntryError.capacity }
            remaining -= member.payload.data.count
        }
    }
}
