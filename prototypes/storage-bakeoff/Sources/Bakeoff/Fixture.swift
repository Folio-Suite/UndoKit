// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation
import UndoKit

let benchScope = UUID(uuidString: "8C985BA0-3261-4884-B440-B44457BFF3E1")!
let benchWorking = UUID(uuidString: "D4FF1CE4-19EA-426A-86F7-C6F01A0EDDC3")!

struct BenchError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func benchFingerprint(_ values: [String]) throws -> Data {
    Data(SHA256.hash(data: try JSONEncoder().encode(values)))
}

@MainActor
protocol BenchHistory: AnyObject, Sendable {
    static func open(root: URL, create: Bool, host: BenchHost) async throws -> Self
    func edit(_ value: String) async throws
    func undo() async throws
    func redo() async throws
    func close() async throws
    var canUndo: Bool { get }
    var canRedo: Bool { get }
}

struct BenchReceipt: Codable {
    let member: UUID
    let before: String
    let after: String
}

/// An independent document store. The same code atomically saves its field and its receipt
/// for both backends. Operations on the single SQLite connection are serialized by lock.
final class BenchHost: @unchecked Sendable {
    private let lock = NSLock()
    private let db: DB
    private let stopAfterHostCommit: Bool

    init(url: URL, create: Bool, stopAfterHostCommit: Bool = false) throws {
        self.stopAfterHostCommit = stopAfterHostCommit
        db = try DB(url, create: create)
        if create {
            try db.transaction {
                try db.exec("CREATE TABLE document (value TEXT NOT NULL)")
                try db.exec("INSERT INTO document VALUES ('')")
                try db.exec("""
                  CREATE TABLE receipt (sequence INTEGER PRIMARY KEY, scope TEXT NOT NULL, generation TEXT NOT NULL,
                    command TEXT NOT NULL, member TEXT NOT NULL, before TEXT NOT NULL, after TEXT NOT NULL)
                  """)
            }
        }
    }

    private func stored(_ token: HistoryToken) throws -> BenchReceipt? {
        let row = try db.rows("SELECT member,before,after FROM receipt WHERE sequence=? AND command=? AND scope=? AND generation=?",
                              [.int(token.sequence), .text(token.command.uuidString), .text(token.scope.uuidString), .text(token.generation.uuidString)]).first
        guard let row else { return nil }
        guard let member = UUID(uuidString: row[0].string) else { throw BenchError("Malformed host receipt") }
        return BenchReceipt(member: member, before: row[1].string, after: row[2].string)
    }

    func receipt(_ token: HistoryToken) throws -> BenchReceipt? {
        try lock.withLock { try stored(token) }
    }

    func apply(_ token: HistoryToken, member: UUID, value: String) throws -> BenchReceipt {
        try lock.withLock {
            if let prior = try stored(token) { return prior }
            let receipt = try db.transaction {
                let before = try db.rows("SELECT value FROM document")[0][0].string
                try db.exec("UPDATE document SET value=?", [.text(value)])
                try db.exec("INSERT INTO receipt VALUES (?,?,?,?,?,?,?)",
                            [.int(token.sequence), .text(token.scope.uuidString), .text(token.generation.uuidString),
                             .text(token.command.uuidString), .text(member.uuidString), .text(before), .text(value)])
                return BenchReceipt(member: member, before: before, after: value)
            }
            if stopAfterHostCommit { _exit(77) }
            return receipt
        }
    }

    func acceptedTokens(_ generation: UUID) throws -> Set<HistoryToken>? {
        try lock.withLock {
            let rows = try db.rows("SELECT sequence,scope,generation,command FROM receipt")
            if rows.isEmpty { return nil }
            return try Set(rows.map { row in
                guard row[1].string == benchScope.uuidString, row[2].string == generation.uuidString,
                      let command = UUID(uuidString: row[3].string) else { throw BenchError("Foreign host receipts") }
                return HistoryToken(scope: benchScope, generation: generation, sequence: row[0].integer, command: command)
            })
        }
    }

    func snapshot() throws -> (value: String, receipts: Int) {
        try lock.withLock {
            (try db.rows("SELECT value FROM document")[0][0].string, Int(try db.rows("SELECT count(*) FROM receipt")[0][0].integer))
        }
    }
}
