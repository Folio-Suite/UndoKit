// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

extension DirectStore {
    func submit(_ command: HistoryCommand) async -> HistoryResult {
        await perform(.command, command: command)
    }
    func undo() async -> HistoryResult { await perform(.undo, command: nil) }
    func redo() async -> HistoryResult { await perform(.redo, command: nil) }

    private func perform(_ kind: HistoryDeliveryKind, command submitted: HistoryCommand?) async -> HistoryResult {
        do { try admit() } catch { return fail(error, stage: .admission) }
        busy = true
        defer { busy = false }
        do {
            let command: HistoryCommand
            let source: Int64
            if let submitted {
                guard submitted.expectedGeneration == nil || submitted.expectedGeneration == generation else {
                    throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
                }
                if let prior = try operation("command=?", [.text(submitted.id.uuidString)]) {
                    let fp = try db.rows("SELECT fingerprint FROM op WHERE scope=? AND seq=?", [key,.int(prior.token.sequence)])
                    guard fp == [[.blob(submitted.fingerprint)]] else {
                        throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
                    }
                    switch prior.stage {
                    case "accepted": return .accepted(prior.receipt)
                    case "rejected": return .rejected
                    case "cancelled": throw busyFailure
                    default: throw directCorrupt()
                    }
                }
                command = submitted
                source = 0
            } else {
                guard kind == .undo ? canUndo : canRedo else { return .rejected }
                let useTransient = kind == .undo ? transientCursor > 0 : transientCursor < transient.count
                let ordered: [HistoryEffect]
                if useTransient {
                    let group = transient[kind == .undo ? transientCursor-1 : transientCursor]
                    source = group.seq
                    ordered = group.effects
                } else {
                    source = kind == .undo ? undoHead : redoHead
                    guard let target = try operation("seq=? AND retained=1 AND stage='accepted' AND kind='command'", [.int(source)])
                    else { throw directCorrupt() }
                    ordered = try effects(target)
                }
                let values = kind == .undo ? Array(ordered.reversed()) : ordered
                let id = UUID()
                command = HistoryCommand(id: id, fingerprint: Data("\(kind.rawValue):\(source):\(id)".utf8),
                    members: values.map { HistoryMember(id: $0.memberID, payload: kind == .undo ? $0.undo : $0.redo) })
            }
            guard !command.fingerprint.isEmpty, command.fingerprint.count <= 4096,
                  directValidate(command.members, limits: limits),
                  command.presentation.map({ $0.data.count <= 4096 && !$0.family.isEmpty && $0.family.utf8.count <= 256 && $0.version > 0 }) ?? true
            else { throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable) }
            try requireCapacity(for: command)
            let op = try write { db in
                guard let row = try db.rows("SELECT next FROM scope WHERE scope=?", [key]).first else { throw directCorrupt() }
                let seq = row[0].integer
                guard seq > 0, seq < Int64.max else { throw directCorrupt() }
                try db.exec("""
                  INSERT INTO op(scope,seq,command,fingerprint,stage,kind,memberCount,source,origin,recording,recorded)
                  VALUES(?,?,?,?,'prepared',?,?,?,?,?,?)
                  """, [key,.int(seq),.text(command.id.uuidString),.blob(command.fingerprint),.text(kind.rawValue),
                        .int(Int64(command.members.count)),.int(source),command.restorationOrigin.map { .text($0.uuidString) } ?? .null,
                        .int(recording ? 1 : 0),.int(Int64(Date().timeIntervalSince1970 * 1000))])
                try db.exec("UPDATE scope SET next=next+1 WHERE scope=?", [key])
                guard let op = try operation("seq=?", [.int(seq)]) else { throw directCorrupt() }
                try put(command.members.map(DirectMember.init), role: "input", op: op)
                if let presentation = command.presentation {
                    try put(DirectPayload(presentation), role: "presentation", op: op)
                }
                return op
            }
            onCommit("prepared")
            try write { _ in try stage(op, from: "prepared", to: "deliveryStarted") }
            onCommit("deliveryStarted")
            try checkFile()
            guard try dataVersion() == version else { throw directMismatch() }
            let delivery = HistoryDelivery(token: op.token, kind: kind, members: command.members, restorationOrigin: op.origin)
            let outcome = await host.deliver(delivery)
            return try await finish(op, outcome: outcome, recovered: false)
        } catch { return fail(error, stage: .finalization) }
    }

    private func stage(_ op: DirectOperation, from: String, to: String) throws {
        try db.exec("UPDATE op SET stage=? WHERE scope=? AND seq=? AND command=? AND stage=?",
                    [.text(to),key,.int(op.token.sequence),.text(op.token.command.uuidString),.text(from)])
        guard try db.rows("SELECT changes()") == [[.int(1)]] else { throw directCorrupt() }
    }

    func reconcile() async -> HistoryResult {
        guard !busy else { return .failure(busyFailure) }
        busy = true
        defer { busy = false }
        do {
            try checkFile()
            guard try dataVersion() == version else { throw directMismatch() }
            guard let op = try pending() else { isSuspended = false; return .rejected }
            switch op.stage {
            case "prepared":
                try write { db in
                    try stage(op, from: "prepared", to: "cancelled")
                    try db.exec("DELETE FROM evidence WHERE scope=? AND seq=?", [key,.int(op.token.sequence)])
                }
                isSuspended = false
                return .failure(busyFailure)
            case "acceptancePending":
                return try publish(op, recovered: true)
            case "rejectionPending":
                return try reject(op)
            case "deliveryStarted", "unresolved":
                let outcome = await host.outcome(for: op.token)
                return try await finish(op, outcome: outcome, recovered: true)
            default: throw directCorrupt()
            }
        } catch { return fail(error, stage: .reconciliation) }
    }

    private func finish(_ op: DirectOperation, outcome: HistoryHostOutcome, recovered: Bool) async throws -> HistoryResult {
        try checkFile()
        guard try dataVersion() == version else { throw directMismatch() }
        let prior = op.stage == "unresolved" ? "unresolved" : "deliveryStarted"
        switch outcome {
        case .accepted(let effects):
            let inputs = try members(op)
            guard directValidate(effects, ids: inputs.map(\.id), limits: limits) else {
                throw HistoryFailure(.hostProtocol, stage: .reconciliation, disposition: .suspended)
            }
            try write { _ in
                try put(effects.map(DirectEffect.init), role: "effect", op: op)
                try stage(op, from: prior, to: "acceptancePending")
            }
            onCommit("acceptancePending")
            return try publish(op, recovered: recovered)
        case .rejected:
            try write { _ in try stage(op, from: prior, to: "rejectionPending") }
            onCommit("rejectionPending")
            return try reject(op)
        case .failure(let failure) where failure.disposition == .usable:
            try write { db in
                try stage(op, from: prior, to: "cancelled")
                try db.exec("DELETE FROM evidence WHERE scope=? AND seq=?", [key,.int(op.token.sequence)])
            }
            isSuspended = false
            return .failure(failure)
        case .unresolved, .failure:
            try write { _ in try stage(op, from: prior, to: "unresolved") }
            throw HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)
        }
    }

    private func reject(_ op: DirectOperation) throws -> HistoryResult {
        try write { db in
            try stage(op, from: "rejectionPending", to: "rejected")
            try db.exec("DELETE FROM evidence WHERE scope=? AND seq=?", [key,.int(op.token.sequence)])
            if op.kind != .command {
                try db.exec("UPDATE scope SET undo=0,redo=0,redoDepth=0 WHERE scope=?", [key])
            }
        }
        if op.kind != .command { transient.removeAll(); transientCursor = 0 }
        try refreshPosition()
        isSuspended = false
        onCommit("rejected")
        return .rejected
    }

    private func publish(_ op: DirectOperation, recovered: Bool) throws -> HistoryResult {
        let seq = SQLValue.int(op.token.sequence)
        let accepted = try write { db in
            let accepted = try effects(op)
            guard try members(op).map(\.id) == accepted.map(\.memberID) else { throw directCorrupt() }
            if op.recording {
                try movePosition(op)
                try db.exec("UPDATE op SET retained=1 WHERE scope=? AND seq=?", [key,seq])
            } else {
                try db.exec("DELETE FROM evidence WHERE scope=? AND seq=? AND role IN ('effect','presentation')", [key,seq])
                try db.exec("UPDATE scope SET undo=0,redo=0,redoDepth=0 WHERE scope=?", [key])
            }
            try db.exec("DELETE FROM evidence WHERE scope=? AND seq=? AND role='input'", [key,seq])
            try stage(op, from: "acceptancePending", to: "accepted")
            return accepted
        }
        if !op.recording && op.token.sequence >= sessionStart {
            switch op.kind {
            case .command:
                transient.removeSubrange(transientCursor...)
                transient.append((op.token.sequence, accepted))
                if transient.count > limits.maxUndoGroups { transient.removeFirst() }
                transientCursor = transient.count
            case .undo where transientCursor > 0: transientCursor -= 1
            case .redo where transientCursor < transient.count: transientCursor += 1
            default:
                // First Off inverse of a retained group becomes its session-only counterpart.
                let swapped = accepted.map {
                    HistoryEffect(memberID: $0.memberID, undo: $0.redo, redo: $0.undo, resources: $0.resources)
                }
                let original = op.kind == .undo ? Array(swapped.reversed()) : swapped
                transient = [(op.source,original)]
                transientCursor = op.kind == .undo ? 0 : 1
            }
        }
        try refreshPosition()
        isSuspended = false
        onCommit("accepted")
        return .accepted(op.receipt)
    }

    private func movePosition(_ op: DirectOperation) throws {
        switch op.kind {
        case .command:
            try db.exec("UPDATE op SET previous=? WHERE scope=? AND seq=?", [.int(undoHead),key,.int(op.token.sequence)])
            try db.exec("UPDATE scope SET undo=?,redo=0,redoDepth=0 WHERE scope=?", [.int(op.token.sequence),key])
        case .undo, .redo:
            guard op.source > 0, op.source == (op.kind == .undo ? undoHead : redoHead),
                  let target = try db.rows("SELECT previous,following FROM op WHERE scope=? AND seq=? AND retained=1",
                                           [key,.int(op.source)]).first else { throw directCorrupt() }
            if op.kind == .undo {
                try db.exec("UPDATE op SET following=? WHERE scope=? AND seq=?", [.int(redoHead),key,.int(op.source)])
                try db.exec("UPDATE scope SET undo=?,redo=?,redoDepth=redoDepth+1 WHERE scope=?", [target[0],.int(op.source),key])
            } else {
                guard let undo = try db.rows("""
                  SELECT seq FROM op WHERE scope=? AND source=? AND kind='undo' AND retained=1
                  ORDER BY seq DESC LIMIT 1
                  """, [key,.int(op.source)]).first else { throw directCorrupt() }
                try db.exec("UPDATE op SET compensation=? WHERE scope=? AND seq=?", [undo[0],key,.int(op.token.sequence)])
                try db.exec("UPDATE scope SET undo=?,redo=?,redoDepth=redoDepth-1 WHERE scope=?", [.int(op.source),target[1],key])
            }
        }
    }
}
