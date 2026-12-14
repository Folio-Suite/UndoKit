// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import Darwin
import Foundation
@testable import UndoKit
import XCTest

private enum Phase: String {
    case prepare, cancel, accept, recover, verify, corrupt

    var status: Int32 {
        switch self {
        case .prepare: 91
        case .accept: 92
        case .cancel, .recover, .verify, .corrupt: 0
        }
    }
}

@MainActor final class HistoryTransactionCrashTests: XCTestCase {
    private let process = HistoryTestProcess(testClass: HistoryTransactionCrashTests.self,
        selector: "UndoKitTests.HistoryTransactionCrashTests/testInterruptedGroupRecovery")
    private let scope = Migration020Fixture.mainScope
    private let command: HistoryCommand = {
        let fixture = Migration020Fixture.command(7, [4, 7])
        let members = fixture.members.map { member in
            var bytes = Data(repeating: 0x30, count: 256)
            bytes.append(member.payload.data)
            return HistoryMember(id: member.id, payload: HistoryPayload(family: member.payload.family, data: bytes))
        }
        return HistoryCommand(id: fixture.id, fingerprint: fixture.fingerprint, members: members,
                              presentation: fixture.presentation)
    }()

    // Each phase starts a new process. A prepared group can be cancelled, while a host-accepted group must survive.
    func testInterruptedGroupRecovery() async throws {
        if try await process.runRequestedPhase({ phase, root in
            try await child(XCTUnwrap(Phase(rawValue: phase)), in: root)
        }) {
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
        for interruptedPhase in [Phase.prepare, .accept] {
            let corrupted = root.appendingPathComponent("corrupted-" + interruptedPhase.rawValue)
            try await run(interruptedPhase, in: createDirectory(corrupted))
            try await run(.corrupt, in: corrupted)
        }
    }

    private func run(_ phase: Phase, in root: URL) async throws {
        try await process.run(phase.rawValue, root: root, expected: phase.status)
    }

    private func createDirectory(_ directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func child(_ phase: Phase, in root: URL) async throws {
        let host = CrashHost(try Migration020Fixture.host(in: root), exitOnAcceptance: phase == .accept)
        let creating = phase.status != 0
        // The saved inputs exceed both new admission limits. The host's smaller effects fit.
        let limits = phase == .recover ? HistoryLimits(maxPayloadBytes: 256, maxMembers: 1) : HistoryLimits()
        let store = try await HistoryStore.open(at: root.appendingPathComponent("History.sqlite"),
            workingIdentity: Migration020Fixture.working, mode: creating ? .create : .existing, limits: limits)
        switch phase {
        case .prepare, .accept:
            try Data("resource".utf8).write(to: host.base.resourceURL)
            let engine = try await store.openScope(scope, mode: .create, host: host)
            if phase == .accept {
                _ = await engine.submit(command)
                XCTFail("Writer returned from host acceptance")
                return
            }
            await process.interruptAtPreparation(status: Phase.prepare.status) {
                _ = await engine.submit(command)
            }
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
        case .corrupt:
            try await verifyCorruptEvidence(store, host: host)
            return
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

    private func verifyCorruptEvidence(_ store: HistoryStore, host: CrashHost) async throws {
        let row = try XCTUnwrap(store.context.fetch(HistoryOperationRecord.fetchRequest()).first)
        let stage = try XCTUnwrap(row.stage)
        var manifest = try XCTUnwrap(row.preparedManifest)
        if stage == "prepared" {
            manifest[manifest.index(before: manifest.endIndex)] ^= 1
            row.preparedManifest = manifest
        } else {
            XCTAssertEqual(stage, "deliveryStarted")
            row.memberCount = 1_001
        }
        let count = row.memberCount
        try store.context.save()
        try await store.close()

        let reopened = try await HistoryStore.open(at: store.url,
            workingIdentity: Migration020Fixture.working, mode: .existing)
        let engine = try await reopened.openScope(scope, mode: .existing, host: host)
        XCTAssertTrue(engine.snapshot.isSuspended)
        guard case .failure(let failure)? = await engine.reconcile() else {
            XCTFail("Corrupt preparation escaped reconciliation")
            try await reopened.close()
            return
        }
        XCTAssertEqual(failure, HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended))
        XCTAssertTrue(try engine.historyPage(limit: 10).isEmpty)
        XCTAssertEqual(try reopened.inspectScope(scope).pendingRecoveryCount, 1)
        let retained = try XCTUnwrap(reopened.context.fetch(HistoryOperationRecord.fetchRequest()).first)
        XCTAssertEqual(retained.stage, stage)
        XCTAssertEqual(retained.memberCount, count)
        XCTAssertEqual(retained.preparedManifest, manifest)
        XCTAssertEqual(retained.fingerprint, command.fingerprint)
        XCTAssertTrue(host.lookups.isEmpty)
        XCTAssertEqual(host.deliveries, 0)
        try await reopened.close()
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
        try await verifyPublished(engine, host: host, canUndo: false)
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

    private func verifyPublished(_ engine: HistoryEngine, host: CrashHost, canUndo: Bool = true) async throws {
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertEqual(engine.snapshot.canUndo, canUndo)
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
