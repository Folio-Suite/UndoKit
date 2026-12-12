// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import CoreData
import Darwin
import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryTransactionCrashTests: XCTestCase {
    private let process = HistoryTestProcess(testClass: HistoryTransactionCrashTests.self,
        selector: "UndoKitTests.HistoryTransactionCrashTests/testInterruptedGroupRecovery")
    private let scope = Migration020Fixture.mainScope
    private let command = Migration020Fixture.command(7, [4, 7])

    func testInterruptedGroupRecovery() async throws {
        if let request = process.request {
            try await child(request.phase, in: request.root)
            try Data().write(to: request.root.appendingPathComponent(request.phase + ".checked"))
            return
        }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let prepared = root.appendingPathComponent("prepared")
        try await process.run("prepare", root: try createDirectory(prepared), expected: 91)
        try await process.run("cancel", root: prepared, expected: 0)
        try requireCheck("cancel", in: prepared)
        let accepted = root.appendingPathComponent("accepted")
        try await process.run("accept", root: try createDirectory(accepted), expected: 92)
        try await process.run("recover", root: accepted, expected: 0)
        try requireCheck("recover", in: accepted)
        try await process.run("verify", root: accepted, expected: 0)
        try requireCheck("verify", in: accepted)
    }

    private func requireCheck(_ phase: String, in root: URL) throws {
        // XCTest can exit successfully when a selector matches no tests.
        _ = try Data(contentsOf: root.appendingPathComponent(phase + ".checked"))
    }

    private func createDirectory(_ directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func child(_ phase: String, in root: URL) async throws {
        let host = CrashHost(try Migration020Fixture.host(in: root), exitOnAcceptance: phase == "accept")
        let creating = phase == "prepare" || phase == "accept"
        let store = try await HistoryStore.open(at: root.appendingPathComponent("History.sqlite"),
            workingIdentity: Migration020Fixture.working, mode: creating ? .create : .existing)
        if creating {
            try Data("resource".utf8).write(to: host.base.resourceURL)
            let engine = try await store.openScope(scope, mode: .create, host: host)
            if phase == "accept" {
                _ = await engine.submit(command)
                XCTFail("Writer returned from host acceptance")
                return
            }
            // This isolated writer has finished registration. Its first synchronous
            // save during submit is the preparation fence, before delivery starts.
            let center = NotificationCenter.default
            let observer = center.addObserver(forName: .NSManagedObjectContextDidSave,
                                              object: nil, queue: nil) { _ in _exit(91) }
            defer { center.removeObserver(observer) }
            _ = await engine.submit(command)
            XCTFail("Writer survived the requested interruption")
            return
        }
        if phase == "verify" {
            let engine = try await store.openScope(scope, mode: .existing, host: host)
            try await verifyPublished(engine, host: host)
            guard case .accepted = await engine.undo() else {
                XCTFail("Cannot undo recovered group")
                return
            }
            XCTAssertEqual(host.base.value, 0)
            guard case .accepted = await engine.redo() else {
                XCTFail("Cannot redo recovered group")
                return
            }
            XCTAssertEqual(host.base.value, 7)
            try await store.close()
            return
        }
        XCTAssertEqual(try store.inspectScope(scope).pendingRecoveryCount, 1)
        XCTAssertTrue(try store.historyPage(scope: scope, limit: 10).isEmpty)
        if phase == "recover" {
            try await recover(store, host: host)
        } else {
            try await verifyCancellation(store, host: host)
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
        if exitOnAcceptance, case .accepted = result { _exit(92) }
        return result
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        lookups.append(token)
        return await base.outcome(for: token)
    }
}
#endif
