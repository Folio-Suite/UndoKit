// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import SQLite3
import UndoKit

private final class DirectOwner {
    let descriptor: Int32
    init(_ url: URL) throws {
        descriptor = Darwin.open(url.appendingPathExtension("owner").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw HistoryFailure(.unavailableStore, stage: .admission, disposition: .usable) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
    }
    deinit { Darwin.close(descriptor) }
}

@MainActor final class DirectStore {
    static let format: Int32 = 0x554B4431  // UKD1
    static let columns = "seq,command,stage,kind,memberCount,source,origin,recording"
    let scope: UUID
    let generation: UUID
    let limits: HistoryLimits
    let url: URL
    let host: any HistoryHost
    let acceptedTokens: @MainActor (UUID) throws -> Set<HistoryToken>?
    let onCommit: @MainActor (String) -> Void
    private var connection: DB?
    private var owner: DirectOwner?
    private let inode: ino_t
    private let device: dev_t
    var sessionStart: Int64 = 0
    var version: Int64 = 0
    var undoHead: Int64 = 0, redoHead: Int64 = 0, redoDepth: Int64 = 0
    var recording = true, busy = false, isSuspended = false
    var transient: [(seq: Int64, effects: [HistoryEffect])] = []
    var transientCursor = 0
    struct Owner {
        weak var value: DirectStore?
    }
    static var owners: [Owner] = []
    var key: SQLValue { .text(scope.uuidString) }
    var db: DB { get throws { guard let connection else { throw busyFailure }; return connection } }
    var busyFailure: HistoryFailure { HistoryFailure(.busy, stage: .admission, disposition: .usable) }

    var canUndo: Bool {
        connection != nil && !isSuspended && (transientCursor > 0 || (undoHead > 0 && redoDepth < limits.maxUndoGroups))
    }
    var canRedo: Bool { connection != nil && !isSuspended && (transientCursor < transient.count || redoHead > 0) }

    private init(db: DB, owner: DirectOwner, url: URL, stat: stat, scope: UUID, generation: UUID, limits: HistoryLimits,
                 host: any HistoryHost, acceptedTokens: @escaping @MainActor (UUID) throws -> Set<HistoryToken>?,
                 onCommit: @escaping @MainActor (String) -> Void) {
        self.connection = db
        self.owner = owner
        self.url = url
        self.inode = stat.st_ino
        self.device = stat.st_dev
        self.scope = scope
        self.generation = generation
        self.limits = limits
        self.host = host
        self.acceptedTokens = acceptedTokens
        self.onCommit = onCommit
    }

    static func open(url: URL, create: Bool, scope: UUID, working: UUID, host: any HistoryHost,
                     limits: HistoryLimits = HistoryLimits(),
                     acceptedTokens: @escaping @MainActor (UUID) throws -> Set<HistoryToken>?,
                     onCommit: @escaping @MainActor (String) -> Void = { _ in }) async throws -> DirectStore {
        guard (1...1000).contains(limits.maxMembers), (1...64*1024*1024).contains(limits.maxPayloadBytes),
              (1...100_000).contains(limits.maxUndoGroups), (1...4_398_046_511_104).contains(limits.maxStoreBytes) else {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        let url = url.standardizedFileURL
        let stamps = try DirectStamp.history(url)
        let fresh = stamps[0] == nil
        let newGeneration = UUID()
        let bound: UUID
        if fresh {
            guard create else { throw HistoryFailure(.missingHistory, stage: .admission, disposition: .suspended) }
            guard stamps.allSatisfy({ $0 == nil }), try (acceptedTokens(newGeneration) ?? []).isEmpty else { throw directMismatch() }
            bound = newGeneration
        } else {
            bound = try inspect(url: url, stamps: stamps, scope: scope, working: working, create: create,
                                newGeneration: newGeneration, acceptedTokens: acceptedTokens)
        }
        owners.removeAll { $0.value == nil || $0.value?.connection == nil }
        let existing = owners.compactMap(\.value).filter { $0.url == url }
        guard !existing.contains(where: { $0.scope == scope }) else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        // A process holds this lease across host delivery and independent document commit.
        let owner = try existing.first?.owner ?? DirectOwner(url)
        guard try DirectStamp.history(url) == stamps else { throw directMismatch() }
        if fresh {
            let fd = Darwin.open(url.path, O_EXCL | O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { throw directMismatch() }
            Darwin.close(fd)
        }
        var stat = stat()
        guard lstat(url.path, &stat) == 0 else { throw directCorrupt() }
        let db = try DB(url, create: false)
        if fresh { try install(db) }
        if create {
            try db.transaction {
                try db.exec("INSERT INTO scope(scope,generation,working) VALUES(?,?,?)",
                            [.text(scope.uuidString), .text(bound.uuidString), .text(working.uuidString)])
            }
        }
        let store = DirectStore(db: db, owner: owner, url: url, stat: stat, scope: scope, generation: bound, limits: limits,
                                host: host, acceptedTokens: acceptedTokens, onCommit: onCommit)
        store.version = try store.dataVersion()
        try store.refreshPosition()
        store.sessionStart = try db.rows("SELECT next FROM scope WHERE scope=?", [store.key])[0][0].integer
        guard try store.dataVersion() == store.version else { throw directMismatch() }
        owners.append(Owner(value: store))
        _ = await store.reconcile()
        return store
    }

    private static func install(_ db: DB) throws {
        try db.transaction {
            try db.exec("PRAGMA application_id=\(format)")
            try db.exec("PRAGMA user_version=1")
            try db.exec("""
              CREATE TABLE scope(scope TEXT PRIMARY KEY, generation TEXT NOT NULL, working TEXT NOT NULL,
                next INTEGER NOT NULL DEFAULT 1, undo INTEGER NOT NULL DEFAULT 0, redo INTEGER NOT NULL DEFAULT 0,
                redoDepth INTEGER NOT NULL DEFAULT 0, recording INTEGER NOT NULL DEFAULT 1) STRICT
              """)
            try db.exec("""
              CREATE TABLE op(scope TEXT NOT NULL,seq INTEGER NOT NULL,command TEXT NOT NULL,fingerprint BLOB NOT NULL,
                stage TEXT NOT NULL,kind TEXT NOT NULL,memberCount INTEGER NOT NULL,source INTEGER NOT NULL DEFAULT 0,
                origin TEXT,recording INTEGER NOT NULL,previous INTEGER NOT NULL DEFAULT 0,following INTEGER NOT NULL DEFAULT 0,
                compensation INTEGER NOT NULL DEFAULT 0,retained INTEGER NOT NULL DEFAULT 0,pinned INTEGER NOT NULL DEFAULT 0,
                recorded INTEGER NOT NULL,PRIMARY KEY(scope,seq),UNIQUE(scope,command)) STRICT
              """)
            try db.exec("CREATE UNIQUE INDEX singlePending ON op(scope) WHERE stage NOT IN ('accepted','rejected','cancelled')")
            try db.exec("""
              CREATE TABLE evidence(scope TEXT NOT NULL,seq INTEGER NOT NULL,role TEXT NOT NULL CHECK(role IN ('input','effect','presentation')),
                body BLOB NOT NULL,digest BLOB NOT NULL,PRIMARY KEY(scope,seq,role)) STRICT
              """)
        }
    }

    func dataVersion() throws -> Int64 { try db.rows("PRAGMA data_version")[0][0].integer }

    func checkFile() throws {
        var stat = stat()
        guard lstat(url.path, &stat) == 0, stat.st_ino == inode, stat.st_dev == device else { throw directMismatch() }
    }

    // The write lock fences another SQLite writer between our version check and commit.
    // A renamed store is also checked on each side of a host delivery.
    func write<T>(_ work: (DB) throws -> T) throws -> T {
        let db = try db
        return try db.transaction {
            try checkFile()
            guard try dataVersion() == version else { throw directMismatch() }
            return try work(db)
        }
    }

    func validateReceipts() throws {
        var tokens = try acceptedTokens(generation) ?? []
        let rows = try db.rows("SELECT seq,command,stage FROM op WHERE scope=?", [key])
        for row in rows { try Self.verifyToken(row, scope: scope, generation: generation, unaccounted: &tokens) }
        guard tokens.isEmpty else { throw directMismatch() }
    }

    func requireCapacity(for command: HistoryCommand) throws {
        var size: Int64 = 0
        for suffix in ["", "-wal", "-shm"] { size += try DirectStamp.at(url.path + suffix)?.size ?? 0 }
        let bytes = command.members.reduce(Int64(0)) { $0 + Int64($1.payload.data.count) }
        let estimate = 2 * bytes + 4 * Int64(limits.maxPayloadBytes) + 1_048_576
        guard size <= limits.maxStoreBytes, estimate <= limits.maxStoreBytes - size else {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        if !recording {
            let live = transient.reduce(Int64(0)) { sum, group in
                sum + group.effects.reduce(Int64(0)) { $0 + Int64($1.undo.data.count + $1.redo.data.count) }
            }
            let budget = min(limits.maxStoreBytes / 4, Int64(limits.maxPayloadBytes) * Int64(limits.maxUndoGroups))
            guard live + 2 * Int64(limits.maxPayloadBytes) <= budget else {
                throw HistoryFailure(.capacity, stage: .admission, disposition: .usable)
            }
        }
    }

    func refreshPosition() throws {
        guard let row = try db.rows("SELECT undo,redo,redoDepth,recording FROM scope WHERE scope=? AND generation=?",
                                    [key, .text(generation.uuidString)]).first else { throw directMismatch() }
        undoHead = row[0].integer
        redoHead = row[1].integer
        redoDepth = row[2].integer
        recording = row[3].integer == 1
        guard undoHead >= 0, redoHead >= 0, redoDepth >= 0, (redoHead == 0) == (redoDepth == 0) else { throw directCorrupt() }
    }

    func admit() throws {
        guard !busy, !isSuspended, connection != nil else { throw busyFailure }
        try checkFile()
        if try dataVersion() != version {
            let observed = try dataVersion()
            try validateReceipts()
            try refreshPosition()
            guard try dataVersion() == observed, try pending() == nil else { throw directMismatch() }
            version = observed
        }
    }

    func pending() throws -> DirectOperation? {
        try operation("stage NOT IN ('accepted','rejected','cancelled')", [])
    }

    func operation(_ predicate: String, _ arguments: [SQLValue]) throws -> DirectOperation? {
        guard let row = try db.rows("SELECT \(Self.columns) FROM op WHERE scope=? AND \(predicate)", [key]+arguments).first
        else { return nil }
        return try DirectOperation(scope: scope, generation: generation, row: row)
    }

    func put<T: Encodable>(_ value: T, role: String, op: DirectOperation) throws {
        let body = try PropertyListEncoder().encode(value)
        try db.exec("INSERT INTO evidence(scope,seq,role,body,digest) VALUES(?,?,?,?,?)",
                    [key, .int(op.token.sequence), .text(role), .blob(body), .blob(op.digest(body, role: role))])
    }

    func read<T: Decodable>(_ type: T.Type, role: String, op: DirectOperation) throws -> T {
        guard let row = try db.rows("SELECT body,digest FROM evidence WHERE scope=? AND seq=? AND role=?",
                                    [.text(op.token.scope.uuidString), .int(op.token.sequence), .text(role)]).first,
              case .blob(let body) = row[0], case .blob(let digest) = row[1],
              op.digest(body, role: role) == digest,
              let result = try? PropertyListDecoder().decode(type, from: body) else { throw directCorrupt() }
        return result
    }

    func members(_ op: DirectOperation) throws -> [HistoryMember] {
        let values = try read([DirectMember].self, role: "input", op: op).map { HistoryMember(id: $0.id, payload: $0.payload.payload) }
        guard values.count == op.count, directValidate(values, limits: limits) else { throw directCorrupt() }
        return values
    }

    func effects(_ op: DirectOperation) throws -> [HistoryEffect] {
        let values = try read([DirectEffect].self, role: "effect", op: op).map(\.effect)
        guard values.count == op.count, directValidate(values, ids: values.map(\.memberID), limits: limits)
        else { throw directCorrupt() }
        return values
    }

    func fail(_ error: Error, stage: HistoryFailureStage) -> HistoryResult {
        let failure = error as? HistoryFailure ?? HistoryFailure(.storage, stage: stage, disposition: .suspended,
                                                                  underlyingDescription: String(describing: error))
        if failure.disposition != .usable { isSuspended = true }
        return .failure(failure)
    }

    func close() throws {
        guard !busy else { throw busyFailure }
        transient.removeAll()
        transientCursor = 0
        connection = nil
        owner = nil
    }
}
