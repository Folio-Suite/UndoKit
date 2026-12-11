// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

private enum ProbeError: Error { case arguments, wrongPage }

// Checkpoints pin host objects without delivering document edits.
private actor CheckpointHost: HistoryHost {
    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome { .rejected }
    func outcome(for token: HistoryToken) async -> HistoryHostOutcome { .rejected }
}

@main @MainActor
private struct ResourcePageProbe {
    static let identity = UUID(uuidString: "CC0CA506-0000-4000-8000-000000000001")!
    static let scope = UUID(uuidString: "CC0CA506-0000-4000-8000-000000000002")!
    static let stores = (0..<4).map { UUID(uuidString: String(format: "CC0CA506-0000-4000-8000-%012d", 10 + $0))! }

    static func references(_ store: UUID) -> [HistoryObjectReference] {
        (0..<128).flatMap { index in
            [nil, "v1"].map { version in
                HistoryObjectReference(storeID: store, objectKey: String(format: "object-%04d", index),
                                       versionKey: version)
            }
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3, ["initialize", "populate", "read"].contains(args[1]) else { throw ProbeError.arguments }
        let create = args[1] == "initialize"
        let store = try await HistoryStore.open(at: URL(fileURLWithPath: args[2]), workingIdentity: identity,
                                                mode: create ? .create : .existing)
        var result: [String: [UInt64]] = [:]
        if args[1] == "read" {
            let expected = references(stores[0])
            var cursor: HistoryObjectReference?
            var position = 0
            repeat {
                let start = DispatchTime.now().uptimeNanoseconds
                let page = try store.requiredObjects(in: stores[0], after: cursor, limit: 64)
                result["pageNS", default: []].append(DispatchTime.now().uptimeNanoseconds - start)
                let expectedRows = Array(expected[position...].prefix(64))
                guard page.objects.map(\.reference) == expectedRows, page.objects.allSatisfy({ $0.referenceCount == 16 }),
                      !expectedRows.isEmpty else { throw ProbeError.wrongPage }
                position += page.objects.count
                cursor = page.nextCursor
                guard cursor == (position < expected.count ? expectedRows.last : nil) else { throw ProbeError.wrongPage }
            } while cursor != nil
            guard position == expected.count else { throw ProbeError.wrongPage }
        } else {
            let engine = try await store.openScope(scope, mode: create ? .create : .existing, host: CheckpointHost())
            if !create {
                let state = HistoryPayload(family: "resource-page", data: Data([1]))
                for _ in 0..<16 {
                    for id in stores {
                        let objects = references(id)
                        let start = DispatchTime.now().uptimeNanoseconds
                        _ = try engine.createCheckpoint(name: nil, state: state, resources: objects)
                        result["checkpointNS", default: []].append(DispatchTime.now().uptimeNanoseconds - start)
                    }
                }
            }
        }
        try await store.close()
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    }
}
