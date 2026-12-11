// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import SQLite3
import XCTest

/// Inspect the published SQLite file without creating or consulting any journals.
enum MigrationDatabaseLayout {
    static func verify(at url: URL) throws {
        var connection: OpaquePointer?
        let immutable = url.absoluteString + "?mode=ro&immutable=1"
        let flags = SQLITE_OPEN_URI | SQLITE_OPEN_READONLY
        let opened = sqlite3_open_v2(immutable, &connection, flags, nil)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(opened, SQLITE_OK)
        let database = try XCTUnwrap(connection)
        let entities = try column("SELECT Z_NAME FROM Z_PRIMARYKEY", in: database)
        XCTAssertEqual(entities.count, 10)
        XCTAssertTrue(entities.contains("HistoryOperationRecord"))
        let indexes = [
            "Z_HistoryOperationRecord_operationReceipts": [
                "ZSCOPEKEY", "ZSEQUENCE", "ZGENERATIONID", "ZCOMMANDID", "ZSTAGE",
            ],
            "Z_HistoryResourceRecord_resourceObject": ["ZSTOREID", "ZOBJECTKEY", "ZVERSIONKEY"],
            "Z_HistoryResourceRecord_resourceOwner": ["ZOWNERTYPE", "ZOWNERKEY"],
        ]
        for (name, columns) in indexes {
            let query = "SELECT name FROM pragma_index_info('\(name)') ORDER BY seqno"
            XCTAssertEqual(try column(query, in: database), columns, name)
        }
    }

    private static func column(_ query: String, in database: OpaquePointer) throws -> [String] {
        var prepared: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, query, -1, &prepared, nil), SQLITE_OK)
        let statement = try XCTUnwrap(prepared)
        defer { sqlite3_finalize(statement) }
        var result = [String]()
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            result.append(String(cString: try XCTUnwrap(sqlite3_column_text(statement, 0))))
            status = sqlite3_step(statement)
        }
        XCTAssertEqual(status, SQLITE_DONE)
        return result
    }
}
