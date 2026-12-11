// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Runs the scale fixture's same commands, host, branch and retention window on direct SQLite.
@main @MainActor
private struct DirectPruningProbe {
    static func lookup(directory: URL, direct: Bool) async throws {
        let url = directory.appendingPathComponent("history/History.sqlite")
        let host = try BenchHost(url: directory.appendingPathComponent("host.sqlite"), create: false)
        let unknown = UUID()
        let samples: [UInt64]
        func measure(_ query: () throws -> Bool) throws -> [UInt64] {
            try (0..<3).map { _ in
                let start = DispatchTime.now().uptimeNanoseconds
                let empty = try query()
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                try require(empty, "Unexpected retained resource on the text-only fixture")
                return elapsed
            }
        }
        if direct {
            let session = try await DirectHistory.open(root: url.deletingLastPathComponent(), create: false, host: host)
            samples = try measure { try session.store.resources().filter { $0.storeID == unknown }.isEmpty }
            try await session.close()
        } else {
            let store = try await HistoryStore.open(at: url, workingIdentity: benchWorking, mode: .existing)
            samples = try measure { try store.requiredObjects(in: unknown, limit: 100).objects.isEmpty }
            try await store.close()
        }
        print(String(decoding: try JSONEncoder().encode(samples), as: UTF8.self))
    }

    static func accepted(_ result: HistoryResult) throws -> HistoryReceipt {
        guard case let .accepted(receipt) = result else { throw BenchError("Unexpected result: \(result)") }
        return receipt
    }

    static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3, ["lookup-staged", "lookup-direct"].contains(args[1]) {
            try await lookup(directory: URL(fileURLWithPath: args[2]), direct: args[1] == "lookup-direct")
            return
        }
        guard args.count == 4, let seed = Int(args[3]), ["create", "reopen"].contains(args[1]) else {
            throw BenchError("Expected create|reopen DIRECTORY SEED")
        }
        let create = args[1] == "create"
        let directory = URL(fileURLWithPath: args[2], isDirectory: true)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let host = try ScaleHost(directory: directory, seed: seed)
        let scope = identifier(seed, 1, 1)
        let working = identifier(seed, 1, 0)
        let history = directory.appendingPathComponent("History.sqlite")
        let limits = HistoryLimits(maxPayloadBytes: 512 * 1024, maxStoreBytes: 1024 * 1024 * 1024,
                                   maxUndoGroups: 100, maxReadPage: 64)
        let receiptURL = directory.appendingPathComponent("Receipts.jsonl")
        func open(_ create: Bool) async throws -> DirectStore {
            try await DirectStore.open(url: history, create: create, scope: scope, working: working,
                                       host: host, limits: limits, acceptedTokens: { generation in
                var tokens: Set<HistoryToken> = []
                for line in try Data(contentsOf: receiptURL).split(separator: 10) {
                    let row = try JSONDecoder().decode(StoredReceipt.self, from: Data(line))
                    let key = row.key.split(separator: ":")
                    guard key.count == 4, UUID(uuidString: String(key[0])) == scope,
                          UUID(uuidString: String(key[1])) == generation,
                          let seq = Int64(key[2]), let id = UUID(uuidString: String(key[3])) else {
                        throw BenchError("Invalid scale host receipt")
                    }
                    tokens.insert(HistoryToken(scope: scope, generation: generation, sequence: seq, command: id))
                }
                return tokens.isEmpty ? nil : tokens
            })
        }
        var store = try await open(create)
        var result: [String: Any] = [:]
        let expectedValue = seed * 100_000 + 2000
        let retired = scaleCommand(seed: seed, index: 2)
        let retiredTokenFile = directory.appendingPathComponent("expected-token.txt")
        if create {
            let start = monotonic()
            var inverseOfHeldTip: UUID?
            for index in 1...1000 {
                if index == 111 {
                    for offset in 0..<100 {
                        let receipt = try accepted(await store.undo())
                        if offset == 0 { inverseOfHeldTip = receipt.groupID }
                    }
                    try require(await host.snapshot().value == seed * 100_000 + 20, "Wrong branch ancestor")
                }
                let receipt = try accepted(await store.submit(scaleCommand(seed: seed, index: index)))
                if index == 2 {
                    try "\(receipt.token.generation):\(receipt.token.sequence):\(receipt.groupID)"
                        .write(to: retiredTokenFile, atomically: true, encoding: .utf8)
                }
            }
            let construction = monotonic() - start
            let first = scaleCommand(seed: seed, index: 1).id
            let tipA = scaleCommand(seed: seed, index: 110).id
            let tipB = scaleCommand(seed: seed, index: 1000).id
            _ = try accepted(await store.submit(HistoryCommand(fingerprint: Data("restore-A".utf8),
                payload: scalePayload(seed * 100_000 + 220), restorationOrigin: tipA)))
            _ = try accepted(await store.submit(HistoryCommand(fingerprint: Data("restore-B".utf8),
                payload: scalePayload(expectedValue), restorationOrigin: tipB)))
            try store.pin(first)
            try store.pin(tipA)
            try store.close()
            store = try await open(false)
            let pruneStart = monotonic()
            var removed = 0, passes = 0
            while true {
                let count = try store.prune(keeping: 100, batch: 64)
                try require((0...64).contains(count), "Invalid retention batch")
                removed += count
                passes += 1
                if count < 64 { break }
                try require(passes < 20, "Retention failed to finish")
            }
            let retention = monotonic() - pruneStart
            let entries = try store.entries()
            let ids = Set(entries.map(\.groupID))
            try require(removed == 999 && passes == 16 && entries.count == 103 &&
                        entries.reduce(0) { $0 + $1.memberCount } == 115, "Retained group/member counts")
            try require([first, tipA, tipB].allSatisfy(ids.contains) && inverseOfHeldTip.map(ids.contains) == true &&
                        !ids.contains(retired.id), "Wrong protected or pruned group")
            result = ["retentionSeconds": retention, "constructionIncludingUndoSeconds": construction,
                      "removedGroups": removed, "consolidationPasses": passes, "retainedGroups": ids.count]
        }
        let receipt = try accepted(await store.submit(retired))
        let expectedToken = try String(contentsOf: retiredTokenFile, encoding: .utf8)
        try require("\(receipt.token.generation):\(receipt.token.sequence):\(receipt.groupID)" == expectedToken,
                    "Pruned retry returned another receipt")
        let final = await host.snapshot()
        try require(final.value == expectedValue && final.deliveries == 1102 && final.members == 1212,
                    "Wrong final host value or receipts")
        result["hostValue"] = final.value
        result["deliveries"] = final.deliveries
        result["members"] = final.members
        result["encodedPayloadBytes"] = final.encodedPayloadBytes
        result["receiptVerified"] = true
        try store.close()
        try await host.close()
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }
}
