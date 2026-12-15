// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryBranchTests: XCTestCase {
    private func submit(_ value: Int, to engine: HistoryEngine, origin: UUID? = nil) async throws -> UUID {
        try accepted(await engine.submit(HistoryCommand(
            fingerprint: Data("set \(value)".utf8), payload: payload(value), restorationOrigin: origin)))
    }

    @discardableResult private func accepted(_ result: HistoryResult) throws -> UUID {
        guard case .accepted(let receipt) = result else {
            throw HistoryFailure(.hostProtocol, stage: .delivery, disposition: .usable)
        }
        return receipt.groupID
    }

    func testUndoAndRedoMoveTheCursorWithoutCreatingBranches() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create,
            host: CounterHost(url: directory.appendingPathComponent("host.json")))
        let reader: any HistoryReading = engine
        let editA = try await submit(1, to: engine)
        let editB = try await submit(2, to: engine)
        for _ in 0..<2 {
            let inverse = try accepted(await engine.undo())
            let page = try reader.branchPage(.ancestry(from: nil), limit: 2)
            XCTAssertEqual(page.position.identity.latestGroupID, inverse)
            XCTAssertEqual(page.position.current, .group(editA))
            XCTAssertEqual(page.position.nextUndo, editA)
            XCTAssertEqual(page.position.nextRedo, editB)
            XCTAssertEqual(page.nodes.map(\.entry.groupID), [editA])
            XCTAssertEqual(page.nodes.first?.parent, .root)
            try accepted(await engine.redo())
        }
        let path = try reader.branchPage(.ancestry(from: nil), limit: 2)
        XCTAssertEqual(path.nodes.map(\.entry.groupID), [editB, editA])
        XCTAssertEqual(path.position.nextUndo, editB)
        XCTAssertNil(path.position.nextRedo)
        XCTAssertEqual(try reader.historyPage(limit: 10).map(\.kind), [.command, .command, .undo, .redo, .undo, .redo])
        try await engine.close()
    }

    func testTwoForksSurviveReopenPreviewRestorationAndUndo() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let hostURL = directory.appendingPathComponent("host.json")
        let scope = UUID(), working = UUID()
        let initial = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
            mode: .create, host: CounterHost(url: hostURL))
        let editA = try await submit(1, to: initial)
        let editB = try await submit(2, to: initial)
        let editC = try await submit(3, to: initial)
        let editD = try await submit(4, to: initial)
        try accepted(await initial.undo())
        try accepted(await initial.undo())
        let editE = try await submit(5, to: initial)
        try await initial.close()

        let host = try CounterHost(url: hostURL)
        let engine = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
            mode: .existing, host: host)
        let reader: any HistoryReading = engine
        let query = HistoryBranchQuery.children(parent: editB)
        let first = try reader.branchPage(query, limit: 1)
        let next = try XCTUnwrap(first.nextCursor)
        let second = try reader.branchPage(query, after: next, limit: 1)
        XCTAssertEqual(first.nodes.map(\.entry.groupID), [editC])
        XCTAssertEqual(second.nodes.map(\.entry.groupID), [editE])
        XCTAssertNil(second.nextCursor)
        XCTAssertNil(second.position.nextRedo)
        try checkAncestry(reader, path: [editD, editC, editB, editA])
        XCTAssertEqual(try tips(reader), [editE, editD])

        let preview = try reconstruct(editD, with: reader, from: host.value)
        XCTAssertEqual(preview, 4)
        XCTAssertEqual(host.value, 5)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(try reader.branchPage(query, limit: 2).position, first.position)

        let restored = try await submit(preview, to: engine, origin: editD)
        let node = try XCTUnwrap(reader.branchPage(.ancestry(from: nil), limit: 1).nodes.first)
        XCTAssertEqual(node.parent, .group(editE))
        XCTAssertEqual(node.entry.restorationOrigin, editD)
        XCTAssertEqual(host.value, 4)
        try accepted(await engine.undo())
        XCTAssertEqual(host.value, 5)
        let alternate = try await submit(6, to: engine)
        XCTAssertEqual(try tips(reader), [alternate, restored, editD])
        XCTAssertEqual(try reader.branchPage(.children(parent: editE), limit: 5).nodes.map(\.entry.groupID),
                       [restored, alternate])
        XCTAssertThrowsError(try reader.branchPage(query, after: next, limit: 1)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict)
        }
        try await engine.close()
    }

    private func checkAncestry(_ reader: any HistoryReading, path: [UUID]) throws {
        let query = HistoryBranchQuery.ancestry(from: path.first)
        let first = try reader.branchPage(query, limit: 2)
        let second = try reader.branchPage(query, after: XCTUnwrap(first.nextCursor), limit: 2)
        XCTAssertEqual((first.nodes + second.nodes).map(\.entry.groupID), path)
        XCTAssertNil(second.nextCursor)
    }

    private func reconstruct(_ target: UUID, with reader: any HistoryReading, from value: Int) throws -> Int {
        let plan = try reader.beginRecoveryPlan(to: .group(target), using: .acceptedEffects)
        defer { reader.releaseRecoveryPlan(plan) }
        var preview = value
        for step in try reader.recoveryPage(plan, limit: 10).steps {
            let effect = try reader.recoveryMaterial(plan, groupID: step.groupID, ordinal: 0)
            let text = try XCTUnwrap(String(data: effect.payload.data, encoding: .utf8))
            preview = try XCTUnwrap(Int(text))
        }
        return preview
    }

    private func tips(_ reader: any HistoryReading) throws -> [UUID] {
        var result: [UUID] = []
        var cursor: HistoryBranchCursor?
        repeat {
            let page = try reader.branchPage(.tips, after: cursor, limit: 2)
            result.append(contentsOf: page.nodes.map(\.entry.groupID))
            cursor = page.nextCursor
        } while cursor != nil
        return result
    }
}

// MARK: - Retention and recording boundaries

extension HistoryBranchTests {
    func testCheckpointTracksTheLogicalStateAndSkipsAreNotGaps() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, host: host)
        let initial = try engine.createCheckpoint(name: "Start", state: payload(0))
        let editA = try await submit(1, to: engine)
        host.rejectNext = true
        guard case .rejected = await engine.submit(HistoryCommand(fingerprint: Data([9]), payload: payload(9)))
        else { XCTFail("Expected a rejected edit"); return }
        _ = try await submit(2, to: engine)
        let undo = try accepted(await engine.undo())
        let saved = try engine.createCheckpoint(name: "Back at A", state: payload(1))
        let first = try engine.branchPage(.checkpoints, limit: 1)
        XCTAssertEqual(first.checkpoints.first?.info, initial)
        XCTAssertEqual(first.checkpoints.first?.position, .root)
        let cursor = try XCTUnwrap(first.nextCursor)
        let second = try engine.branchPage(.checkpoints, after: cursor, limit: 1)
        XCTAssertEqual(second.checkpoints.first?.info, saved)
        XCTAssertEqual(second.checkpoints.first?.position, .group(editA))
        XCTAssertEqual(second.position.identity.latestGroupID, undo)
        XCTAssertNil(second.nextCursor)
        XCTAssertThrowsError(try engine.branchPage(.tips, after: cursor, limit: 1))
        XCTAssertTrue(try engine.branchPage(.gaps, limit: 2).gaps.isEmpty)
        try accepted(await engine.undo())
        XCTAssertEqual(try engine.branchPage(.tips, limit: 3).position.current, .root)
        _ = try await submit(3, to: engine)
        let roots = try engine.branchPage(.children(parent: nil), limit: 5)
        XCTAssertEqual(roots.nodes.map(\.parent), [.root, .root])
        try await engine.close()
    }

    func testPruningKeepsHeldEvidenceButDoesNotBridgeMissingParents() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create,
            host: CounterHost(url: directory.appendingPathComponent("host.json")),
            limits: HistoryLimits(maxUndoGroups: 1))
        let editA = try await submit(1, to: engine)
        let hold = try engine.holdDetail(from: editA, through: editA)
        _ = try await submit(2, to: engine)
        _ = try await submit(3, to: engine)
        let editD = try await submit(4, to: engine)
        let boundary = try engine.createCheckpoint(name: "Four", state: payload(4))
        let old = try XCTUnwrap(engine.branchPage(.ancestry(from: nil), limit: 1).nextCursor)
        let result = try engine.consolidateHistory(through: boundary.id,
            policy: HistoryRetentionPolicy(targetDetailedGroups: 0))
        XCTAssertEqual(result.removedGroups, 2)
        XCTAssertThrowsError(try engine.branchPage(.ancestry(from: nil), after: old, limit: 2))
        let kept = try engine.branchPage(.ancestry(from: editA), limit: 2)
        XCTAssertEqual(kept.nodes.first?.recovery, .gap)
        XCTAssertThrowsError(try engine.beginRecoveryPlan(to: .group(editA), using: .acceptedEffects))
        let gaps = try engine.branchPage(.gaps, limit: 1)
        XCTAssertEqual(gaps.gaps, [2...2])
        XCTAssertEqual(try engine.branchPage(.gaps, after: XCTUnwrap(gaps.nextCursor), limit: 1).gaps, [3...3])
        let undoD = try accepted(await engine.undo())
        try accepted(await engine.redo())
        let missing = try engine.branchPage(.ancestry(from: undoD), limit: 1)
        XCTAssertTrue(missing.nodes.isEmpty)
        XCTAssertEqual(missing.ancestryStart, .unavailable)
        XCTAssertEqual(missing.position.current, .group(editD))
        let editE = try await submit(5, to: engine)
        let path = try engine.branchPage(.ancestry(from: nil), limit: 4)
        XCTAssertEqual(path.nodes.map(\.entry.groupID), [editE, editD])
        XCTAssertEqual(path.nodes.map(\.parent), [.group(editD), .unavailable])
        XCTAssertEqual(path.nodes.map(\.recovery), [.fromCurrent, .fromCurrent])
        XCTAssertEqual(try engine.branchPage(.children(parent: editD), limit: 1).nodes.first?.entry.groupID, editE)
        try engine.releaseHold(hold.id)
        try await engine.close()
    }

    func testRecordingBoundaryAndResetDoNotAttachNewHistoryToTheOldPath() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create,
            host: CounterHost(url: directory.appendingPathComponent("host.json")))
        let original = try await submit(1, to: engine)
        try engine.setRecording(.off)
        let transient = try await submit(2, to: engine)
        let off = try engine.branchPage(.ancestry(from: nil), limit: 1)
        XCTAssertEqual(off.position.current, .recordingBoundary)
        XCTAssertEqual(off.position.nextUndo, transient)
        XCTAssertTrue(off.nodes.isEmpty)
        let baseline = try XCTUnwrap(engine.setRecording(.on, baseline: payload(2)))
        let checkpoints = try engine.branchPage(.checkpoints, limit: 1)
        XCTAssertEqual(checkpoints.checkpoints.first?.info.id, baseline)
        XCTAssertEqual(checkpoints.checkpoints.first?.position, .recordingBoundary)
        let first = try await submit(3, to: engine)
        let second = try await submit(4, to: engine)
        let fresh = try engine.branchPage(.ancestry(from: nil), limit: 4)
        XCTAssertEqual(fresh.nodes.map(\.entry.groupID), [second, first])
        XCTAssertEqual(fresh.nodes.last?.parent, .recordingBoundary)
        XCTAssertEqual(try engine.branchPage(.ancestry(from: original), limit: 1).nodes.first?.recovery,
                       .recordingBoundary)
        let old = try XCTUnwrap(engine.branchPage(.ancestry(from: nil), limit: 1).nextCursor)
        _ = try engine.clearHistory(adopting: payload(4))
        XCTAssertThrowsError(try engine.branchPage(.ancestry(from: nil), after: old, limit: 1)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict)
        }
        let cleared = try engine.branchPage(.tips, limit: 3)
        XCTAssertEqual(cleared.position.current, .root)
        XCTAssertNotEqual(cleared.position.identity.generation, fresh.position.identity.generation)
        XCTAssertTrue(cleared.nodes.isEmpty)
        XCTAssertTrue(try engine.branchPage(.gaps, limit: 1).gaps.isEmpty)
        try await engine.close()
    }

    func testRepeatedForksPreserveTheOriginalRootOrRecordingBoundary() async throws {
        for boundary in [HistoryBranchLink.root, .recordingBoundary] {
            let directory = try testDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
                scope: UUID(), workingIdentity: UUID(), mode: .create,
                host: CounterHost(url: directory.appendingPathComponent("host.json")))
            if boundary == .recordingBoundary {
                try engine.setRecording(.off)
                _ = try await submit(9, to: engine)
                _ = try engine.setRecording(.on, baseline: payload(9))
            }
            var undos: [UUID] = []
            for value in 1...35 {
                _ = try await submit(value, to: engine)
                undos.append(try accepted(await engine.undo()))
                XCTAssertEqual(try engine.branchPage(.tips, limit: 1).position.current, boundary)
            }
            _ = try await submit(36, to: engine)
            for undo in [try XCTUnwrap(undos.first), try XCTUnwrap(undos.last)] {
                let page = try engine.branchPage(.ancestry(from: undo), limit: 1)
                XCTAssertTrue(page.nodes.isEmpty)
                XCTAssertEqual(page.ancestryStart, boundary)
                XCTAssertNotEqual(page.position.current, boundary)
            }
            let roots = try engine.branchPage(.children(parent: nil), limit: 36)
            XCTAssertEqual(roots.nodes.map(\.parent), Array(repeating: boundary, count: 36))
            try await engine.close()
        }
    }

    func testSmallPagesCanStartAtTheTipOfALargeHistory() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = RecordingCounterHost()
        let engine = try await HistoryEngine.open(at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, host: host,
            limits: HistoryLimits(maxUndoGroups: 3, maxReadPage: 7))
        let count = ProcessInfo.processInfo.environment["UNDOKIT_SCALE_SMOKE"] == "1" ? 1_024 : 32
        var ids: [UUID] = []
        for value in 1...count { ids.append(try await submit(value, to: engine)) }
        let snapshot = engine.snapshot
        let path = try engine.branchPage(.ancestry(from: nil), limit: 7)
        XCTAssertEqual(path.nodes.map(\.entry.groupID), Array(ids.suffix(7).reversed()))
        let middle = try engine.branchPage(.ancestry(from: ids[17]), limit: 2)
        XCTAssertEqual(middle.nodes.map(\.entry.groupID), [ids[17], ids[16]])
        let leaves = try engine.branchPage(.tips, limit: 1)
        XCTAssertEqual(leaves.nodes.map(\.entry.groupID), [ids[count - 1]])
        XCTAssertNotNil(leaves.nextCursor)
        XCTAssertThrowsError(try engine.branchPage(.tips, limit: 0))
        XCTAssertThrowsError(try engine.branchPage(.tips, limit: 8))
        XCTAssertEqual(host.deliveries, count)
        XCTAssertEqual(engine.snapshot, snapshot)
        try await engine.close()
    }
}
