// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import SQLite3
import UndoKit

// A read-only SQLite connection may update a live -shm file. Validate a checkpointed main
// file as immutable, and replay a WAL only in a private snapshot. The writer is opened
// after successful admission and a second file-identity check under the writer lease.
struct DirectStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: Int
    let modifiedNS: Int
    let changed: Int
    let changedNS: Int

    static func at(_ path: String) throws -> Self? {
        var s = stat()
        if lstat(path, &s) != 0 {
            if errno == ENOENT { return nil }
            throw directCorrupt()
        }
        guard (s.st_mode & S_IFMT) == S_IFREG else { throw directCorrupt() }
        return Self(device: s.st_dev, inode: s.st_ino, size: s.st_size,
                    modified: s.st_mtimespec.tv_sec, modifiedNS: s.st_mtimespec.tv_nsec,
                    changed: s.st_ctimespec.tv_sec, changedNS: s.st_ctimespec.tv_nsec)
    }

    static func history(_ url: URL) throws -> [Self?] {
        try ["", "-wal", "-journal"].map { try at(url.path + $0) }
    }
}

private final class DirectReader {
    private var handle: OpaquePointer?

    init(_ url: URL, immutable: Bool) throws {
        let name = immutable ? url.absoluteString + "?immutable=1" : url.path
        guard sqlite3_open_v2(name, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw directCorrupt()
        }
    }
    deinit { sqlite3_close(handle) }

    func rows(_ query: String, _ values: [String] = [], _ consume: ([SQLValue]) throws -> Void) throws {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK else { throw directCorrupt() }
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(index+1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw directCorrupt() }
        }
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            let row = try (0..<sqlite3_column_count(stmt)).map { index -> SQLValue in
                switch sqlite3_column_type(stmt,index) {
                case SQLITE_INTEGER: return .int(sqlite3_column_int64(stmt,index))
                case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(stmt,index)))
                case SQLITE_NULL: return .null
                default: throw directCorrupt()
                }
            }
            try consume(row)
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else { throw directCorrupt() }
    }
}

extension DirectStore {
    static func verifyToken(_ row: [SQLValue], scope: UUID, generation: UUID,
                            unaccounted: inout Set<HistoryToken>) throws {
        guard case .text(let cmd) = row[1], let command = UUID(uuidString: cmd), case .int(let seq) = row[0],
              seq > 0, case .text(let stage) = row[2] else { throw directCorrupt() }
        let token = HistoryToken(scope: scope, generation: generation, sequence: seq, command: command)
        switch stage {
        case "accepted", "acceptancePending":
            guard unaccounted.remove(token) != nil else { throw directMismatch() }
        case "deliveryStarted", "unresolved": unaccounted.remove(token)
        case "prepared", "cancelled", "rejected", "rejectionPending":
            guard !unaccounted.contains(token) else { throw directMismatch() }
        default: throw directCorrupt()
        }
    }

    static func inspect(url: URL, stamps: [DirectStamp?], scope: UUID, working: UUID, create: Bool,
                        newGeneration: UUID, acceptedTokens: @MainActor (UUID) throws -> Set<HistoryToken>?) throws -> UUID {
        let manager = FileManager.default
        var scratch: URL?
        defer { if let scratch { try? manager.removeItem(at: scratch) } }
        guard stamps[2]?.size ?? 0 == 0 else { throw directCorrupt() }
        let location: URL
        let wal = stamps[1]?.size ?? 0 > 0
        if wal {
            let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: dir, withIntermediateDirectories: false)
            scratch = dir
            location = dir.appendingPathComponent("History.sqlite")
            try manager.copyItem(at: url, to: location)
            try manager.copyItem(atPath: url.path + "-wal", toPath: location.path + "-wal")
        } else { location = url }
        let reader = try DirectReader(location, immutable: !wal)
        let compatibility = HistoryFailure(.compatibility, stage: .admission, disposition: .suspended)
        do {
            try reader.rows("PRAGMA application_id") { guard $0 == [.int(Int64(format))] else { throw compatibility } }
            try reader.rows("PRAGMA user_version") { guard $0 == [.int(1)] else { throw compatibility } }
        } catch { throw compatibility }
        var tables = Set<String>()
        try reader.rows("SELECT name,strict FROM pragma_table_list WHERE name IN ('scope','op','evidence')") {
            guard case .text(let name) = $0[0], $0[1] == .int(1) else { throw directCorrupt() }
            tables.insert(name)
        }
        guard tables == ["scope","op","evidence"] else { throw directCorrupt() }
        var bound: UUID?
        try reader.rows("SELECT scope,generation,working FROM scope") { row in
            guard case .text(let key) = row[0], case .text(let gen) = row[1], let generation = UUID(uuidString: gen),
                  row[2] == .text(working.uuidString) else { throw directMismatch() }
            if key == scope.uuidString { bound = generation }
        }
        let generation: UUID
        if let bound {
            guard !create else { throw directMismatch() }
            generation = bound
        } else {
            guard create else { throw directMismatch() }
            generation = newGeneration
        }
        var tokens = try acceptedTokens(generation) ?? []
        try reader.rows("SELECT seq,command,stage FROM op WHERE scope=?", [scope.uuidString]) {
            try verifyToken($0, scope: scope, generation: generation, unaccounted: &tokens)
        }
        guard tokens.isEmpty else { throw directMismatch() }
        return generation
    }
}
