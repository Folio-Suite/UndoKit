// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import CoreData
import Darwin
import Foundation
import UndoKit
import XCTest

private enum Phase: String {
    case prepare, cancel, accept, recover, verify

    var status: Int32 {
        switch self {
        case .prepare: 91
        case .accept: 92
        case .cancel, .recover, .verify: 0
        }
    }
}

@MainActor final class HistoryTransactionCrashTests: XCTestCase {
    private let process = HistoryTestProcess(testClass: HistoryTransactionCrashTests.self,
        selector: "UndoKitTests.HistoryTransactionCrashTests/testInterruptedGroupRecovery")
    private let scope = Migration020Fixture.mainScope
    private let command = Migration020Fixture.command(7, [4, 7])

    func testInterruptedGroupRecovery() async throws {
        if let request = process.request {
            try await child(XCTUnwrap(Phase(rawValue: request.phase)), in: request.root)
            try Data().write(to: request.root.appendingPathComponent(request.phase + ".checked"))
            return
        }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let prepared = root.appendingPathComponent("prepared")
        try await run(.prepare, in: createDirectory(prepared))
        try await run(.cancel, in: prepared)
        let accepted = root.appendingPathComponent("accepted")
        try await run(.accept, in: createDirectory(accepted))
        try await run(.recover, in: accepted)
        try await run(.verify, in: accepted)
    }

    private func run(_ phase: Phase, in root: URL) async throws {
        try await process.run(phase.rawValue, root: root, expected: phase.status)
        // XCTest can exit successfully when a selector matches no tests.
        if phase.status == 0 {
            _ = try Data(contentsOf: root.appendingPathComponent(phase.rawValue + ".checked"))
        }
    }

    private func createDirectory(_ directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func child(_ phase: Phase, in root: URL) async throws {
        let host = CrashHost(try Migration020Fixture.host(in: root), exitOnAcceptance: phase == .accept)
        let creating = phase.status != 0
        let store = try await HistoryStore.open(at: root.appendingPathComponent("History.sqlite"),
            workingIdentity: Migration020Fixture.working, mode: creating ? .create : .existing)
        switch phase {
        case .prepare, .accept:
            try Data("resource".utf8).write(to: host.base.resourceURL)
            let engine = try await store.openScope(scope, mode: .create, host: host)
            if phase == .accept {
                _ = await engine.submit(command)
                XCTFail("Writer returned from host acceptance")
                return
            }
            // This isolated writer has finished registration. Its first synchronous
            // save during submit is the preparation fence, before delivery starts.
            let center = NotificationCenter.default
            let observer = center.addObserver(forName: .NSManagedObjectContextDidSave,
                                              object: nil, queue: nil) { _ in _exit(Phase.prepare.status) }
            defer { center.removeObserver(observer) }
            _ = await engine.submit(command)
            XCTFail("Writer survived the requested interruption")
        case .verify:
            let engine = try await store.openScope(scope, mode: .existing, host: host)
            try await verifyPublished(engine, host: host)
            let undo = try Migration020Fixture.accepted(await engine.undo())
            let inverse = try XCTUnwrap(host.base.receipts.first { $0.command == undo.token.command })
            XCTAssertEqual(inverse.effects.map(\.after), [4, 0])
            XCTAssertEqual(host.base.value, 0)
            let redo = try Migration020Fixture.accepted(await engine.redo())
            let replay = try XCTUnwrap(host.base.receipts.first { $0.command == redo.token.command })
            XCTAssertEqual(replay.effects.map(\.after), [4, 7])
            XCTAssertEqual(host.base.value, 7)
            XCTAssertEqual(host.deliveries, 2)
        case .cancel, .recover:
            XCTAssertEqual(try store.inspectScope(scope).pendingRecoveryCount, 1)
            XCTAssertTrue(try store.historyPage(scope: scope, limit: 10).isEmpty)
            if phase == .recover {
                try await recover(store, host: host)
            } else {
                try await verifyCancellation(store, host: host)
            }
        }
        try await store.close()
    }

    private func verifyCancellation(_ store: HistoryStore, host: CrashHost) async throws {
        let engine = try await store.openScope(scope, mode: .existing, host: host)
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertFalse(engine.snapshot.canUndo)
        XCTAssertEqual(try store.inspectScope(scope).pendingRecoveryCount, 0)
        XCTAssertTrue(try engine.historyPage(limit: 10).isEmpty)
        guard case .failure(let failure) = await engine.submit(command) else {
            XCTFail("An interrupted preparation was redelivered")
            return
        }
        XCTAssertEqual(failure.cause, .busy)
        XCTAssertEqual(failure.disposition, .usable)
        XCTAssertTrue(host.base.receipts.isEmpty)
        XCTAssertTrue(host.lookups.isEmpty)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(host.base.value, 0)
    }

    private func recover(_ store: HistoryStore, host: CrashHost) async throws {
        let bytes = try Data(contentsOf: host.base.url)
        let token = try acceptedToken(host.base)
        host.base.hideOutcome = true
        let engine = try await store.openScope(scope, mode: .existing, host: host)
        XCTAssertEqual(host.lookups, [token])
        XCTAssertTrue(engine.snapshot.isSuspended)
        XCTAssertFalse(engine.snapshot.canUndo)
        guard case .failure(let failure)? = await engine.reconcile() else {
            XCTFail("Missing host evidence must keep history suspended")
            return
        }
        XCTAssertEqual(failure.cause, .unresolved)
        XCTAssertEqual(failure.disposition, .suspended)
        XCTAssertTrue(try engine.historyPage(limit: 10).isEmpty)
        XCTAssertEqual(try store.inspectScope(scope).pendingRecoveryCount, 1)
        host.base.hideOutcome = false
        guard case .accepted(let receipt)? = await engine.reconcile() else {
            XCTFail("Authoritative receipt did not resolve the group")
            return
        }
        XCTAssertEqual(receipt.token, token)
        XCTAssertEqual(try store.inspectScope(scope).pendingRecoveryCount, 0)
        try await verifyPublished(engine, host: host)
        XCTAssertEqual(try Data(contentsOf: host.base.url), bytes)
    }

    private func acceptedToken(_ host: PersistenceEvidenceHost) throws -> HistoryToken {
        XCTAssertEqual(host.receipts.count, 1)
        let receipt = try XCTUnwrap(host.receipts.first)
        XCTAssertTrue(receipt.accepted)
        XCTAssertEqual(receipt.command, command.id)
        XCTAssertEqual(receipt.scope, scope)
        XCTAssertEqual(receipt.effects.map(\.member), command.members.map(\.id))
        XCTAssertEqual(receipt.effects.map(\.before), [0, 4])
        XCTAssertEqual(receipt.effects.map(\.after), [4, 7])
        return HistoryToken(scope: scope, generation: receipt.generation,
                            sequence: receipt.sequence, command: command.id)
    }

    private func verifyPublished(_ engine: HistoryEngine, host: CrashHost) async throws {
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertTrue(engine.snapshot.canUndo)
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.memberCount), [2])
        guard case .accepted(let retry) = await engine.submit(command) else {
            XCTFail("Exact retry lost its receipt")
            return
        }
        XCTAssertEqual(retry.token, try acceptedToken(host.base))
        let page = try engine.historyPage(limit: 10)
        XCTAssertEqual(page.map(\.groupID), [command.id])
        XCTAssertEqual(page.map(\.memberCount), [2])
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(host.base.applicationCount, 1)
        XCTAssertEqual(host.base.deliveryCount, 1)
        XCTAssertEqual(host.base.value, 7)
    }
}

@MainActor private final class CrashHost: HistoryHost {
    let base: PersistenceEvidenceHost
    let exitOnAcceptance: Bool
    var deliveries = 0
    var lookups: [HistoryToken] = []

    init(_ base: PersistenceEvidenceHost, exitOnAcceptance: Bool) {
        self.base = base
        self.exitOnAcceptance = exitOnAcceptance
    }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        let result = await base.deliver(delivery)
        // The host has replaced its state and receipt together. UndoKit has
        // not received the outcome and cannot have finalized the group.
        if exitOnAcceptance, case .accepted = result { _exit(Phase.accept.status) }
        return result
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        lookups.append(token)
        return await base.outcome(for: token)
    }
}
#endif
