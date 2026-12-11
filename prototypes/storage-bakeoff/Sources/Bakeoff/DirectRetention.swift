// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

extension DirectStore {
    func setRecording(_ enabled: Bool) throws {
        try admit()
        guard recording != enabled else { return }
        try write { db in try db.exec("UPDATE scope SET recording=? WHERE scope=?", [.int(enabled ? 1 : 0),key]) }
        if enabled { transient.removeAll(); transientCursor = 0 }
        try refreshPosition()
    }

    func entries() throws -> [HistoryEntry] {
        try checkFile()
        let rows = try db.rows("""
          SELECT a.command,a.seq,a.kind,s.command,c.command,a.origin,a.memberCount,a.recorded FROM op a
          LEFT JOIN op s ON s.scope=a.scope AND s.seq=a.source
          LEFT JOIN op c ON c.scope=a.scope AND c.seq=a.compensation
          WHERE a.scope=? AND a.stage='accepted' AND a.retained=1 ORDER BY a.seq DESC
          """, [key])
        return try rows.map { row in
            func id(_ column: Int) throws -> UUID? {
                if row[column] == .null { return nil }
                guard case .text(let text) = row[column], let id = UUID(uuidString: text) else { throw directCorrupt() }
                return id
            }
            guard let group = try id(0), let kind = HistoryEntryKind(rawValue: row[2].string) else { throw directCorrupt() }
            return try HistoryEntry(groupID: group, sequence: row[1].integer, kind: kind, sourceGroupID: id(3),
                compensationGroupID: id(4), restorationOrigin: id(5), memberCount: Int(row[6].integer),
                recordedAt: Date(timeIntervalSince1970: Double(row[7].integer) / 1000))
        }
    }

    func resources() throws -> Set<HistoryObjectReference> {
        try checkFile()
        let db = try db
        try db.exec("BEGIN")
        defer { try? db.exec("ROLLBACK") }
        // Missing ownership metadata or a delivery whose effect is unproven cannot authorize release.
        guard try db.rows("""
          SELECT 1 FROM evidence e LEFT JOIN op o ON o.scope=e.scope AND o.seq=e.seq
          LEFT JOIN scope s ON s.scope=e.scope WHERE e.role='effect' AND
          (s.scope IS NULL OR o.seq IS NULL OR NOT (o.stage='acceptancePending' OR (o.stage='accepted' AND o.retained=1)))
          LIMIT 1
          """).isEmpty else { throw directCorrupt() }
        guard try db.rows("SELECT 1 FROM op WHERE stage IN ('deliveryStarted','unresolved') LIMIT 1").isEmpty else {
            throw HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)
        }
        var refs = Set<HistoryObjectReference>()
        // Every committed effect is an owner, including unpublished acceptance in another scope.
        for row in try db.rows("""
            SELECT a.seq,a.command,a.stage,a.kind,a.memberCount,a.source,a.origin,a.recording,a.scope,s.generation
            FROM op a JOIN scope s ON s.scope=a.scope
            WHERE a.stage='acceptancePending' OR (a.stage='accepted' AND a.retained=1)
            """) {
            guard let scope = UUID(uuidString: row[8].string), let generation = UUID(uuidString: row[9].string) else { throw directCorrupt() }
            let op = try DirectOperation(scope: scope, generation: generation, row: Array(row.prefix(8)))
            refs.formUnion(try effects(op).flatMap(\.resources))
        }
        for owner in Self.owners.compactMap(\.value) where owner.url == url {
            for group in owner.transient { refs.formUnion(group.effects.flatMap(\.resources)) }
        }
        return refs
    }

    func pin(_ groupID: UUID) throws { try setPin(true, groupID) }
    func unpin(_ groupID: UUID) throws { try setPin(false, groupID) }
    private func setPin(_ enabled: Bool, _ id: UUID) throws {
        try admit()
        try write { db in
            try db.exec("UPDATE op SET pinned=? WHERE scope=? AND command=? AND retained=1",
                        [.int(enabled ? 1 : 0),key,.text(id.uuidString)])
            guard try db.rows("SELECT changes()") == [[.int(1)]] else {
                throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
            }
        }
    }

    // Compact receipts in place. A pruning transaction removes complete groups only and
    // cannot discard a structural partner or cross the oldest still-eligible Undo group.
    func prune(keeping newest: Int, batch: Int = 64) throws -> Int {
        try admit()
        guard newest >= 0, (1...1000).contains(batch) else { throw busyFailure }
        let removed = try write { db in
            let rows = try db.rows("""
              SELECT seq,source,compensation,pinned,previous,following FROM op
              WHERE scope=? AND stage='accepted' AND retained=1 ORDER BY seq DESC
              """, [key])
            let bySequence = Dictionary(uniqueKeysWithValues: rows.map { ($0[0].integer,$0) })
            var protected = Set(rows.prefix(max(1,newest)).map { $0[0].integer })
            var relatives = [Int64:Set<Int64>]()
            for r in rows {
                let seq = r[0].integer
                if r[3].integer != 0 { protected.insert(seq) }
                for partner in [r[1].integer,r[2].integer] where partner != 0 {
                    guard bySequence[partner] != nil else { throw directCorrupt() }
                    relatives[seq,default: []].insert(partner)
                    relatives[partner,default: []].insert(seq)
                }
            }
            for (head, length, column) in [(undoHead,max(0,limits.maxUndoGroups-Int(redoDepth)),4),
                                            (redoHead,Int(redoDepth),5)] {
                var cursor = head
                for _ in 0..<length {
                    if cursor == 0 { break }
                    guard let row = bySequence[cursor] else { throw directCorrupt() }
                    protected.insert(cursor)
                    cursor = row[column].integer
                }
            }
            var pending = Array(protected)
            while let seq = pending.popLast() {
                for partner in relatives[seq] ?? [] where protected.insert(partner).inserted { pending.append(partner) }
            }
            let removed = rows.lazy.map { $0[0].integer }.filter { !protected.contains($0) }.prefix(batch)
            let ids = Array(removed)
            guard !ids.isEmpty else { return 0 }
            let list = ids.map { _ in "?" }.joined(separator: ",")
            let args = [key] + ids.map(SQLValue.int)
            try db.exec("DELETE FROM evidence WHERE scope=? AND seq IN (\(list))", args)
            try db.exec("""
              UPDATE op SET retained=0,memberCount=0,origin=NULL,source=0,compensation=0,previous=0,following=0
              WHERE scope=? AND seq IN (\(list))
              """,args)
            // A newly submitted Command on a partially undone branch must never walk across a gap.
            try db.exec("UPDATE op SET previous=0 WHERE scope=? AND previous IN (\(list))",args)
            try db.exec("UPDATE scope SET undo=0 WHERE scope=? AND undo IN (\(list))",args)
            return ids.count
        }
        try refreshPosition()
        return removed
    }
}
