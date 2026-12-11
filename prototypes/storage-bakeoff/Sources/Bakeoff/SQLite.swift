// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import SQLite3

enum SQLValue: Equatable {
    case text(String), blob(Data), int(Int64), null

    var string: String { guard case .text(let value) = self else { preconditionFailure("expected TEXT") }; return value }
    var data: Data { guard case .blob(let value) = self else { preconditionFailure("expected BLOB") }; return value }
    var integer: Int64 { guard case .int(let value) = self else { preconditionFailure("expected INTEGER") }; return value }
}

final class DB {
    private let handle: OpaquePointer

    init(_ url: URL, create: Bool) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "no database handle"
            sqlite3_close(database)
            throw BenchError("Open \(url.lastPathComponent): \(message)")
        }
        handle = database
        guard try rows("PRAGMA journal_mode=WAL") == [[.text("wal")]] else { throw BenchError("WAL unavailable") }
        try exec("PRAGMA synchronous=FULL")
        try exec("PRAGMA checkpoint_fullfsync=ON")
    }

    deinit { sqlite3_close(handle) }

    private func statement<T>(_ sql: String, _ values: [SQLValue],
                              _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error(sql) }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_parameter_count(stmt) == Int32(values.count) else { throw BenchError("Bind count in \(sql)") }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let i = Int32(offset + 1)
            let result: Int32
            switch value {
            case .int(let n): result = sqlite3_bind_int64(stmt, i, n)
            case .text(let text): result = sqlite3_bind_text(stmt, i, text, -1, transient)
            case .null: result = sqlite3_bind_null(stmt, i)
            case .blob(let data):
                result = data.isEmpty ? sqlite3_bind_zeroblob(stmt, i, 0) : data.withUnsafeBytes {
                    sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32($0.count), transient)
                }
            }
            guard result == SQLITE_OK else { throw error(sql) }
        }
        return try body(stmt)
    }

    func exec(_ sql: String, _ values: [SQLValue] = []) throws {
        try statement(sql, values) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw error(sql) }
        }
    }

    func rows(_ sql: String, _ values: [SQLValue] = []) throws -> [[SQLValue]] {
        try statement(sql, values) { stmt in
            var result: [[SQLValue]] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                result.append(try (0..<sqlite3_column_count(stmt)).map { column in
                    switch sqlite3_column_type(stmt, column) {
                    case SQLITE_NULL: return .null
                    case SQLITE_INTEGER: return .int(sqlite3_column_int64(stmt, column))
                    case SQLITE_TEXT: return .text(String(cString: sqlite3_column_text(stmt, column)))
                    case SQLITE_BLOB:
                        let count = Int(sqlite3_column_bytes(stmt, column))
                        return .blob(count == 0 ? Data() : Data(bytes: sqlite3_column_blob(stmt, column)!, count: count))
                    default: throw BenchError("Unsupported SQLite column type in \(sql)")
                    }
                })
                step = sqlite3_step(stmt)
            }
            guard step == SQLITE_DONE else { throw error(sql) }
            return result
        }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func error(_ sql: String) -> BenchError {
        BenchError("\(sql): \(String(cString: sqlite3_errmsg(handle)))")
    }
}
