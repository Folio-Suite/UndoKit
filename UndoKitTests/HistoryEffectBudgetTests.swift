// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryEffectBudgetTests: XCTestCase {
    // Both members fit separately. Together their ten bytes exceed the eight-byte limit in just one direction.
    func testGroupedEffectsMustFitEachDirectionAndRemainAvailableForReconciliation() async throws {
        for oversizedDirection in [Direction.undo, .redo] {
            let directory = try testDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let host = BudgetHost(undoBytes: oversizedDirection == .undo ? [5, 5] : [3, 3],
                                 redoBytes: oversizedDirection == .redo ? [5, 5] : [3, 3])
            let engine = try await open(directory, host: host)
            let command = groupedCommand()

            guard case .failure(let uncertain) = await engine.submit(command) else {
                XCTFail("The interrupted delivery should remain unresolved")
                try await engine.close()
                continue
            }
            XCTAssertEqual(uncertain.cause, .unresolved)
            XCTAssertTrue(engine.snapshot.isSuspended)

            guard case .failure(let invalidEvidence)? = await engine.reconcile() else {
                XCTFail("Oversized \(oversizedDirection) evidence should remain suspended")
                try await engine.close()
                continue
            }
            XCTAssertEqual(invalidEvidence.cause, .hostProtocol)
            XCTAssertEqual(invalidEvidence.disposition, .suspended)
            XCTAssertTrue(engine.snapshot.isSuspended)
            XCTAssertEqual(try engine.historyPage(limit: 10).count, 0)
            guard case .failure(let stillInvalid)? = await engine.reconcile() else {
                XCTFail("Rejected host evidence should remain available for a later reconciliation")
                try await engine.close()
                continue
            }
            XCTAssertEqual(stillInvalid.cause, .hostProtocol)
            XCTAssertEqual(try engine.historyPage(limit: 10).count, 0)
            XCTAssertEqual(host.outcomeLookups, 2)
            try await engine.close()
        }
    }

    // Each direction gets the full eight bytes, even though the two directions together use sixteen.
    func testExactDirectionalBudgetsReconcileAndSupportUndoRedoWithRecordingOff() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = BudgetHost(undoBytes: [4, 4], redoBytes: [4, 4])
        let engine = try await open(directory, host: host)
        try engine.setRecording(.off)
        let command = groupedCommand()

        guard case .failure(let unresolved) = await engine.submit(command) else {
            XCTFail("The interrupted delivery should remain unresolved")
            try await engine.close()
            return
        }
        XCTAssertEqual(unresolved.cause, .unresolved)
        guard case .accepted? = await engine.reconcile() else {
            XCTFail("Exact per-direction limits should finalize during reconciliation")
            try await engine.close()
            return
        }
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertTrue(engine.snapshot.canUndo)
        guard case .accepted = await engine.undo() else {
            XCTFail("Recording Off Undo should accept exact-limit effects")
            try await engine.close()
            return
        }
        XCTAssertTrue(engine.snapshot.canRedo)
        guard case .accepted = await engine.redo() else {
            XCTFail("Recording Off Redo should accept exact-limit effects")
            try await engine.close()
            return
        }
        XCTAssertEqual(host.deliveries, 3)
        try await engine.close()
    }

    func testOlderGroupOverCurrentBudgetRemainsIntactUntilLimitsPermitUndo() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = BudgetHost(undoBytes: [5, 5], redoBytes: [3, 3])
        let identity = UUID()
        let scope = UUID()
        func open(_ mode: HistoryOpenMode, budget: Int) async throws -> HistoryEngine {
            try await HistoryEngine.open(
                at: directory.appendingPathComponent("History.sqlite"), scope: scope,
                workingIdentity: identity, mode: mode, host: host,
                limits: HistoryLimits(maxPayloadBytes: budget, maxMembers: 2))
        }
        let original = try await open(.create, budget: 10)
        let command = groupedCommand()
        _ = await original.submit(command)
        _ = await original.reconcile()
        XCTAssertTrue(original.snapshot.canUndo)
        try await original.close()
        let restricted = try await open(.existing, budget: 8)
        XCTAssertFalse(restricted.snapshot.canUndo)
        XCTAssertEqual(try restricted.historyPage(limit: 1).first?.groupID, command.id)
        guard case .failure(let refusal) = await restricted.undo() else {
            XCTFail("An oversized group cannot be split")
            return
        }
        XCTAssertEqual(refusal.cause, .capacity)
        XCTAssertEqual(host.deliveries, 1)
        try await restricted.close()
        let restored = try await open(.existing, budget: 10)
        guard case .accepted = await restored.undo() else {
            XCTFail("The preserved group should be reversible under the original budget")
            return
        }
        XCTAssertEqual(host.deliveries, 2)
        try await restored.close()
    }

    private enum Direction: Equatable { case undo, redo }

    private func open(_ directory: URL, host: BudgetHost) async throws -> HistoryEngine {
        try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, host: host,
            limits: HistoryLimits(maxPayloadBytes: 8, maxMembers: 2))
    }

    private func groupedCommand() -> HistoryCommand {
        HistoryCommand(fingerprint: Data("grouped".utf8), members: [
            HistoryMember(payload: HistoryPayload(family: "budget", data: Data([1]))),
            HistoryMember(payload: HistoryPayload(family: "budget", data: Data([2]))),
        ])
    }
}

@MainActor private final class BudgetHost: HistoryHost {
    private let undoBytes: [Int]
    private let redoBytes: [Int]
    private var latest: [HistoryEffect] = []
    private var shouldInterruptDelivery = true
    private(set) var deliveries = 0
    private(set) var outcomeLookups = 0

    init(undoBytes: [Int], redoBytes: [Int]) {
        self.undoBytes = undoBytes
        self.redoBytes = redoBytes
    }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        latest = delivery.members.enumerated().map { index, member in
            HistoryEffect(memberID: member.id,
                undo: HistoryPayload(family: "budget", data: Data(repeating: 1, count: undoBytes[index])),
                redo: HistoryPayload(family: "budget", data: Data(repeating: 2, count: redoBytes[index])))
        }
        if shouldInterruptDelivery {
            shouldInterruptDelivery = false
            return .unresolved
        }
        return .accepted(latest)
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        outcomeLookups += 1
        return .accepted(latest)
    }
}
