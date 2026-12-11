// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UndoKit

// Throwaway, one-scope history. The host's document and receipts live outside this database.
@MainActor
final class ObjectHistory: BenchHistory {
    private enum Kind: String, Codable { case edit, undo, redo }

    private struct Intent: Codable {
        let kind: Kind
        let member: UUID
        let value: String
        let target: Data?
    }

    // The next link is the remainder of this object's undo or redo stack. Reverses links
    // an inverse to the exact object it consumed, even after another edit cuts off redo.
    private struct Group: Codable {
        let kind: Kind
        let next: Data?
        let reverses: Data?
        let member: UUID
        let before: String
        let after: String
    }

    private var connection: DB?
    private let host: BenchHost
    private let generation: UUID
    private var undoHead: Data?
    private var redoHead: Data?
    private var nextSequence: Int64

    private var db: DB {
        get throws {
            guard let connection else { throw BenchError("object history is closed") }
            return connection
        }
    }

    var canUndo: Bool { undoHead != nil }
    var canRedo: Bool { redoHead != nil }

    private init(_ db: DB, _ host: BenchHost, _ generation: UUID, undo: Data?, redo: Data?, next: Int64) {
        self.connection = db
        self.host = host
        self.generation = generation
        self.undoHead = undo
        self.redoHead = redo
        self.nextSequence = next
    }

    static func open(root: URL, create: Bool, host: BenchHost) async throws -> ObjectHistory {
        let url = root.appendingPathComponent("History.sqlite")
        let db = try DB(url, create: create)
        // Hold ownership between the four history commits, including across host delivery.
        guard try db.rows("PRAGMA locking_mode=EXCLUSIVE") == [[.text("exclusive")]] else {
            throw BenchError("could not take exclusive history ownership")
        }
        if create {
            try db.transaction {
                try db.exec("CREATE TABLE refs (singleton INTEGER PRIMARY KEY CHECK(singleton=1), scope TEXT, working TEXT, generation TEXT, undo BLOB, redo BLOB)")
                try db.exec("CREATE TABLE objects (hash BLOB PRIMARY KEY, body BLOB NOT NULL) WITHOUT ROWID")
                try db.exec("""
                    CREATE TABLE events (seq INTEGER PRIMARY KEY, command TEXT UNIQUE NOT NULL,
                        stage TEXT NOT NULL, fingerprint BLOB NOT NULL, request BLOB, object BLOB)
                    """)
                try db.exec("CREATE UNIQUE INDEX inflight ON events ((1)) WHERE stage IN ('prepared','started','observed')")
                try db.exec("INSERT INTO refs VALUES(1,?,?,?,NULL,NULL)",
                            [.text(benchScope.uuidString), .text(benchWorking.uuidString), .text(UUID().uuidString)])
            }
        } else {
            // SQLite applies exclusive mode on the first write transaction. Take the
            // reservation before reading refs or consulting the host, even on reopen.
            try db.transaction {}
        }
        guard let row = try db.rows("SELECT generation,undo,redo FROM refs WHERE scope=? AND working=?",
                                    [.text(benchScope.uuidString), .text(benchWorking.uuidString)]).first,
              let generation = UUID(uuidString: row[0].string) else { throw BenchError("history identity mismatch") }
        let next = try db.rows("SELECT COALESCE(MAX(seq),0)+1 FROM events")[0][0].integer
        let store = ObjectHistory(db, host, generation, undo: blob(row[1]), redo: blob(row[2]), next: next)
        if !create { try store.verifyAndRecover() }
        return store
    }

    private static func blob(_ value: SQLValue) -> Data? {
        if case .blob(let bytes) = value { return bytes }
        return nil
    }

    private func token(sequence: Int64, command: UUID) -> HistoryToken {
        HistoryToken(scope: benchScope, generation: generation, sequence: sequence, command: command)
    }

    private func verifyAndRecover() throws {
        var hostTokens = try host.acceptedTokens(generation) ?? []
        for row in try db.rows("SELECT seq,command FROM events WHERE stage='accepted'") {
            guard let id = UUID(uuidString: row[1].string),
                  hostTokens.remove(token(sequence: row[0].integer, command: id)) != nil else {
                throw BenchError("host is missing an accepted history receipt")
            }
        }
        let pending = try db.rows("SELECT seq,command,stage,request,object FROM events WHERE stage IN ('prepared','started','observed')").first
        guard let row = pending else {
            guard hostTokens.isEmpty else { throw BenchError("host contains foreign receipts") }
            return
        }
        guard let id = UUID(uuidString: row[1].string) else { throw BenchError("invalid pending command") }
        let token = token(sequence: row[0].integer, command: id)
        let hostAccepted = hostTokens.remove(token) != nil
        guard hostTokens.isEmpty else { throw BenchError("host contains foreign receipts") }
        let intent = try JSONDecoder().decode(Intent.self, from: row[3].data)
        let target = try intent.target.map(load)
        switch row[2].string {
        case "prepared":
            guard !hostAccepted else { throw BenchError("receipt precedes delivery") }
            try db.exec("UPDATE events SET stage='cancelled',request=NULL WHERE seq=?", [.int(token.sequence)])
        case "started":
            guard hostAccepted, let receipt = try host.receipt(token) else { throw BenchError("host outcome unresolved") }
            try observe(intent, token: token, receipt: receipt, target: target)
        case "observed":
            guard hostAccepted else { throw BenchError("missing observed receipt") }
            let digest = row[4].data
            _ = try load(digest)
            try finalize(intent, token: token, object: digest, target: target)
        default:
            throw BenchError("unknown pending stage")
        }
    }

    private func load(_ digest: Data) throws -> Group {
        guard let row = try db.rows("SELECT body FROM objects WHERE hash=?", [.blob(digest)]).first,
              Data(SHA256.hash(data: row[0].data)) == digest else { throw BenchError("missing or corrupt history object") }
        return try JSONDecoder().decode(Group.self, from: row[0].data)
    }

    func edit(_ value: String) async throws {
        try deliver(Intent(kind: .edit, member: UUID(), value: value, target: nil), target: nil)
    }

    func undo() async throws { try inverse(.undo, head: undoHead) }
    func redo() async throws { try inverse(.redo, head: redoHead) }

    private func inverse(_ kind: Kind, head: Data?) throws {
        guard let head else { throw BenchError("no eligible history object") }
        let group = try load(head)
        try deliver(Intent(kind: kind, member: group.member, value: group.before, target: head), target: group)
    }

    private func deliver(_ intent: Intent, target: Group?) throws {
        let token = token(sequence: nextSequence, command: UUID())
        let request = try JSONEncoder().encode(intent)
        let fingerprint = try benchFingerprint([intent.value])
        try db.exec("INSERT INTO events(seq,command,stage,fingerprint,request) VALUES(?,?,'prepared',?,?)",
                    [.int(token.sequence), .text(token.command.uuidString), .blob(fingerprint), .blob(request)])
        nextSequence += 1
        try db.exec("UPDATE events SET stage='started' WHERE seq=?", [.int(token.sequence)])
        let receipt = try host.apply(token, member: intent.member, value: intent.value)
        try observe(intent, token: token, receipt: receipt, target: target)
    }

    private func observe(_ intent: Intent, token: HistoryToken, receipt: BenchReceipt, target: Group?) throws {
        guard receipt.member == intent.member, receipt.after == intent.value else { throw BenchError("unexpected host effect") }
        let group = Group(kind: intent.kind, next: intent.kind == .undo ? redoHead : undoHead,
                          reverses: intent.target, member: receipt.member, before: receipt.before, after: receipt.after)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(group)
        let hash = Data(SHA256.hash(data: body))
        try db.transaction {
            try db.exec("INSERT INTO objects(hash,body) VALUES(?,?) ON CONFLICT(hash) DO NOTHING", [.blob(hash), .blob(body)])
            try db.exec("UPDATE events SET stage='observed',object=? WHERE seq=?", [.blob(hash), .int(token.sequence)])
        }
        try finalize(intent, token: token, object: hash, target: target)
    }

    private func finalize(_ intent: Intent, token: HistoryToken, object: Data, target: Group?) throws {
        let undo: Data?
        let redo: Data?
        switch intent.kind {
        case .edit:
            undo = object
            redo = nil
        case .undo:
            guard intent.target == undoHead, let target else { throw BenchError("undo position changed") }
            undo = target.next
            redo = object
        case .redo:
            guard intent.target == redoHead, let target else { throw BenchError("redo position changed") }
            undo = object
            redo = target.next
        }
        try db.transaction {
            try db.exec("UPDATE refs SET undo=?,redo=? WHERE singleton=1",
                        [undo.map(SQLValue.blob) ?? .null, redo.map(SQLValue.blob) ?? .null])
            try db.exec("UPDATE events SET stage='accepted',request=NULL WHERE seq=?", [.int(token.sequence)])
        }
        undoHead = undo
        redoHead = redo
    }

    func close() async throws { connection = nil }
}
