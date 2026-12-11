// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

// Fixed-size printable ASCII. The same index always produces the same field value in either backend.
private func field(_ index: Int, bytes: Int) -> String {
    if index == 0 { return "" }
    var result = Array(String(format: "%012d/", index).utf8)
    var state = UInt64(index)
    while result.count < bytes {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        result.append(65 + UInt8((state >> 32) % 26))
    }
    return String(decoding: result, as: UTF8.self)
}

private func verify(_ host: BenchHost, value: String, count: Int) throws {
    let snapshot = try host.snapshot()
    guard snapshot.value == value, snapshot.receipts == count else {
        throw BenchError("Host mismatch at receipt \(count), got \(snapshot.receipts) receipts")
    }
}

private func isReceiptMismatch(_ error: Error) -> Bool {
    if let issue = error as? HistoryFailure {
        return issue.cause == .identityConflict && issue.stage == .admission
            && issue.disposition == .suspended
            && issue.underlyingDescription == "The document and history have different accepted receipts."
    }
    guard let issue = error as? BenchError else { return false }
    return issue.description == "host is missing an accepted history receipt"
        || issue.description == "host contains foreign receipts"
}

@main @MainActor
struct Probe {
    static func main() async throws {
        let args = CommandLine.arguments
        let tracing = args.count == 9 && args[2] == "trace" && Array(args.suffix(2)) == ["-com.apple.CoreData.SQLDebug", "1"]
        guard (args.count == 7 || tracing), let depth = Int(args[4]), depth >= 2, let edits = Int(args[5]), edits >= 1,
              let bytes = Int(args[6]), bytes >= 13 else {
            throw BenchError("Bakeoff core|objects|direct seed|measure|reopen <directory> <depth>=2+ <edits>=1+ <bytes>=13+")
        }
        let type: any BenchHistory.Type
        switch args[1] {
        case "core": type = CoreHistory.self
        case "objects": type = ObjectHistory.self
        case "direct": type = DirectHistory.self
        default: throw BenchError("Unknown backend")
        }
        let mode = args[2], directory = URL(fileURLWithPath: args[3], isDirectory: true)
        let root = directory.appendingPathComponent("history", isDirectory: true)
        if mode == "seed" { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        let start = DispatchTime.now().uptimeNanoseconds
        let host = try BenchHost(url: directory.appendingPathComponent("host.sqlite"), create: mode == "seed",
                                 stopAfterHostCommit: mode == "crash")
        if mode == "mismatch" || mode == "refuse-open" {
            let before = try host.snapshot()
            if mode == "mismatch" { try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 1) }
            let session: any BenchHistory
            do { session = try await type.open(root: root, create: false, host: host) }
            catch {
                guard isReceiptMismatch(error) else { throw error }
                try verify(host, value: before.value, count: before.receipts)
                print(#"{"mismatchRefused":true,"valueVerified":true}"#)
                return
            }
            try await session.close()
            throw BenchError("Opened history from another fork")
        }
        let session = try await type.open(root: root, create: mode == "seed", host: host)
        let availability = (session.canUndo, session.canRedo)
        let openNS = DispatchTime.now().uptimeNanoseconds - start
        var json: [String: Any] = ["valueVerified": true]

        switch mode {
        case "seed":
            for i in 1...depth { try await session.edit(field(i, bytes: bytes)) }
            try verify(host, value: field(depth, bytes: bytes), count: depth)
            guard (session.canUndo, session.canRedo) == (true, false) else { throw BenchError("Seed position") }
        case "open-only", "edit-one", "undo-one":
            guard availability == (true, false) else { throw BenchError("Seed availability") }
            try verify(host, value: field(depth, bytes: bytes), count: depth)
            if mode == "edit-one" {
                try await session.edit(field(depth + 1, bytes: bytes))
                try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 1)
            } else if mode == "undo-one" {
                try await session.undo()
                try verify(host, value: field(depth - 1, bytes: bytes), count: depth + 1)
            }
        case "trace":
            // Keep host verification and opening outside the SQL diagnostic intervals.
            try await session.edit(field(depth + 1, bytes: bytes))
            func mark(_ value: String) {
                FileHandle.standardError.write(Data(("BAKEOFF-SQL " + value + "\n").utf8))
            }
            mark("EDIT BEGIN")
            try await session.edit(field(depth + 2, bytes: bytes))
            mark("EDIT END")
            mark("UNDO BEGIN")
            try await session.undo()
            mark("UNDO END")
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 3)
        case "branch":
            try await session.undo()
            try await session.undo()
            try await session.redo()
            try verify(host, value: field(depth - 1, bytes: bytes), count: depth + 3)
            try await session.edit(field(depth + 1, bytes: bytes))
            guard (session.canUndo, session.canRedo) == (true, false) else { throw BenchError("Branch position") }
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 4)
        case "reopen-branch":
            guard availability == (true, false) else { throw BenchError("Reopened branch position") }
            try await session.undo()
            try verify(host, value: field(depth - 1, bytes: bytes), count: depth + 5)
            try await session.undo()
            try verify(host, value: field(depth - 2, bytes: bytes), count: depth + 6)
            try await session.redo()
            try await session.redo()
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 8)
            guard (session.canUndo, session.canRedo) == (true, false) else { throw BenchError("Branch traversal") }
        case "measure", "journal-session":
            guard availability == (true, false) else { throw BenchError("Initial position") }
            try verify(host, value: field(depth, bytes: bytes), count: depth)
            var editNS: [UInt64] = [], undoNS: [UInt64] = []
            var journal: [Int] = []
            func sampleJournal() throws {
                guard mode == "journal-session" else { return }
                let file = root.appendingPathComponent("History.sqlite-wal")
                guard let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    throw BenchError("Missing pinned history journal")
                }
                journal.append(bytes)
            }
            try sampleJournal()
            for i in 1...edits {
                let value = field(depth + i, bytes: bytes)
                let tick = DispatchTime.now().uptimeNanoseconds
                try await session.edit(value)
                editNS.append(DispatchTime.now().uptimeNanoseconds - tick)
                try verify(host, value: value, count: depth + i)
            }
            try sampleJournal()
            for i in 1...(edits + 1) {
                let tick = DispatchTime.now().uptimeNanoseconds
                try await session.undo()
                undoNS.append(DispatchTime.now().uptimeNanoseconds - tick)
                try verify(host, value: field(depth + edits - i, bytes: bytes), count: depth + edits + i)
            }
            try sampleJournal()
            guard (session.canUndo, session.canRedo) == (true, true) else { throw BenchError("Measured position") }
            json["editNS"] = editNS
            json["undoNS"] = undoNS
            if !journal.isEmpty { json["walSizeAfterOpenEditsUndos"] = journal }
        case "reopen":
            guard availability == (true, true) else { throw BenchError("Reopened position") }
            let count = depth + 2 * edits + 1
            try verify(host, value: field(depth - 1, bytes: bytes), count: count)
            try await session.redo()
            try verify(host, value: field(depth, bytes: bytes), count: count + 1)
            try await session.undo()
            try verify(host, value: field(depth - 1, bytes: bytes), count: count + 2)
            json["reopenNS"] = openNS
        case "crash", "fork":
            try await session.edit(field(depth + 1, bytes: bytes))
            if mode == "crash" { throw BenchError("Crash injection did not fire") }
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 1)
        case "recovered":
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 1)
            guard availability == (true, false) else { throw BenchError("Recovered position") }
            try await session.undo()
            try verify(host, value: field(depth, bytes: bytes), count: depth + 2)
            try await session.redo()
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 3)
        case "matched":
            try verify(host, value: field(depth + 1, bytes: bytes), count: depth + 1)
            guard availability == (true, false) else { throw BenchError("Fork position") }
        default: throw BenchError("Unknown mode")
        }
        try await session.close()
        let result = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
    }
}
