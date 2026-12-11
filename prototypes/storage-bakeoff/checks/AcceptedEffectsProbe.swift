// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation
@testable import UndoKit

/// Companion process for staged_recovery.py. Uses the same on-disk host as the package tests.
@MainActor private final class ReopeningHost: HistoryHost {
    let evidence: PersistenceEvidenceHost
    var deliveries = 0
    var lookups = 0

    init(_ evidence: PersistenceEvidenceHost) { self.evidence = evidence }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        return await evidence.deliver(delivery)
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        lookups += 1
        return .unresolved
    }
}

@main @MainActor
private struct AcceptedEffectsProbe {
    struct Failure: Error { let message: String }

    static let identity = UUID(uuidString: "6D7AB729-5526-489B-A9A7-38E020397862")!
    static let scope = UUID(uuidString: "02A65AD2-FBDD-40C8-82B5-479D50FB475B")!
    static let resource = HistoryObjectReference(storeID: identity, objectKey: "process-test", versionKey: "1")
    static let command = HistoryCommand(
        id: UUID(uuidString: "88899900-0000-4000-8000-000000000001")!,
        fingerprint: Data("set four then seven".utf8), members: [
            HistoryMember(id: UUID(uuidString: "88899900-0000-4000-8000-000000000002")!,
                          payload: PersistenceEvidenceHost.payload(4)),
            HistoryMember(id: UUID(uuidString: "88899900-0000-4000-8000-000000000003")!,
                          payload: PersistenceEvidenceHost.payload(7))
        ])

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 3 else { throw Failure(message: "expected phase and fixture directory") }
        let phase = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let url = root.appendingPathComponent("History.sqlite")
        let host = try PersistenceEvidenceHost(directory: root, resource: resource)
        if phase == "crash" {
            try Data("protected".utf8).write(to: host.resourceURL)
            let store = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create)
            let engine = try await store.openScope(scope, mode: .create, host: host)
            // A synchronous notification arrives after the SQLite commit and before the coordinator
            // returns from saveContext and proceeds to finalization. Exit without cleanup/checkpoint.
            let observer = NotificationCenter.default.addObserver(
                forName: .NSManagedObjectContextDidSave, object: nil, queue: nil
            ) { note in
                let updated = note.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? []
                if updated.contains(where: {
                    $0.entity.name == "HistoryOperationRecord" && $0.value(forKey: "stage") as? String == "acceptancePending"
                }) { _exit(78) }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            _ = await engine.submit(command)
            throw Failure(message: "accepted evidence did not trigger process exit")
        }

        if phase == "refuse" {
            do {
                let unexpected = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .existing)
                try await unexpected.close()
                throw Failure(message: "incompatible pending store opened")
            } catch let failure as HistoryFailure {
                try check(failure.cause == .compatibility, "unexpected refusal: \(failure)")
            }
            return
        }

        let before = try Data(contentsOf: host.url)
        guard let original = host.receipts.first(where: { $0.command == command.id }) else {
            throw Failure(message: "original receipt missing")
        }
        let receipt = HistoryToken(scope: original.scope, generation: original.generation,
                                   sequence: original.sequence, command: original.command)
        let adapter = ReopeningHost(host)
        let store = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .existing)
        try store.validateHostReceipts(for: scope) { generation in
            guard generation == receipt.generation else { throw Failure(message: "wrong generation") }
            return [receipt]
        }
        let pins = try store.requiredObjects(in: resource.storeID, limit: 10).objects
        try check(pins.map(\.reference) == [resource], "pending resource not protected")
        if phase == "recover" {
            try check(try store.inspectScope(scope).pendingRecoveryCount == 1, "pending evidence missing")
            try check(try store.historyPage(scope: scope, limit: 5).isEmpty, "pending group visible")
        }
        let engine = try await store.openScope(scope, mode: .existing, host: adapter)
        let groups = try engine.historyPage(limit: 5)
        try check(groups.map(\.groupID) == [command.id] && groups.map(\.memberCount) == [2], "incomplete group")
        guard case .accepted(let replay) = await engine.submit(command) else { throw Failure(message: "retry failed") }
        try check(replay.token == receipt && replay.groupID == command.id, "receipt changed")
        try check(!engine.snapshot.isSuspended && engine.snapshot.canUndo && !engine.snapshot.canRedo, "bad position")
        try check(adapter.lookups == 0 && adapter.deliveries == 0, "recovery required another host call")
        try check(try Data(contentsOf: host.url) == before && host.deliveryCount == 1, "host changed during recovery")
        if phase == "traverse" {
            guard case .accepted(let undo) = await engine.undo(), host.value == 0,
                  let inverse = host.receipts.first(where: { $0.command == undo.token.command }),
                  inverse.effects.map(\.member) == Array(command.members.map(\.id).reversed()),
                  inverse.effects.map(\.after) == [4, 0],
                  case .accepted(let redo) = await engine.redo(), host.value == 7,
                  let forward = host.receipts.first(where: { $0.command == redo.token.command }),
                  forward.effects.map(\.member) == command.members.map(\.id),
                  forward.effects.map(\.after) == [4, 7] else { throw Failure(message: "wrong traversal") }
            try check(adapter.deliveries == 2 && host.deliveryCount == 3 && adapter.lookups == 0, "extra delivery")
        } else { try check(phase == "recover", "unknown phase") }
        try await store.close()
    }
}
