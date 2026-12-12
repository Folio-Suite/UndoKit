// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension UndoKitTests {
    func testUncertainHeadReturnsFollowersUnexecutedAndNeverReplaysThem() async throws {
        let pair = try await openQueuedPair(losingReply: true)
        pair.host.resumeDelivery()
        let activeResult = await pair.first.result()
        let followerResult = await pair.waiting.result()
        XCTAssertEqual(
            activeResult, .failure(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)))
        XCTAssertEqual(
            followerResult, .failure(HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)))
        guard case .accepted = await pair.engine.reconcile() else {
            XCTFail("Receipt must reconcile")
            return
        }
        XCTAssertEqual(pair.host.deliveries, 1)
        XCTAssertEqual(pair.host.value, 1)
        XCTAssertEqual(try pair.engine.historyPage(limit: 10).count, 1)
        try await pair.engine.close()
    }

    func testDuplicateIdentityDoesNotRedeliverAndChangedIntentConflicts() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host
        )
        let id = UUID()
        let original = HistoryCommand(id: id, fingerprint: Data("set 4".utf8), payload: payload(4))
        guard case .accepted(let first) = await engine.submit(original) else {
            XCTFail("First command failed")
            return
        }
        guard case .accepted(let retry) = await engine.submit(original) else {
            XCTFail("Retry failed")
            return
        }
        XCTAssertEqual(first, retry)
        XCTAssertEqual(host.deliveries, 1)
        let conflict = HistoryCommand(id: id, fingerprint: Data("set 5".utf8), payload: payload(5))
        guard case .failure(let failure) = await engine.submit(conflict) else {
            XCTFail("Identity reused for changed intent")
            return
        }
        XCTAssertEqual(failure.cause, .identityConflict)
        XCTAssertEqual(host.value, 4)
        XCTAssertEqual(host.deliveries, 1)
        try await engine.close()
    }

    func testHardCapacityRefusesBeforeHostDelivery() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host,
            limits: HistoryLimits(maxPayloadBytes: 1)
        )
        let result = await engine.submit(HistoryCommand(fingerprint: Data("set 10".utf8), payload: payload(10)))
        guard case .failure(let failure) = result else {
            XCTFail("Oversized payload accepted")
            return
        }
        XCTAssertEqual(failure.cause, .capacity)
        XCTAssertEqual(failure.stage, .admission)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(host.value, 0)
        try await engine.close()
    }

    func testConcurrentSubmissionPreservesAdmissionOrderAcrossHostSuspension() async throws {
        let pair = try await openQueuedPair()
        XCTAssertEqual(pair.host.deliveries, 1)
        XCTAssertTrue(pair.engine.snapshot.hasPending)
        pair.host.resumeDelivery()
        let firstResult = await pair.first.result()
        let secondResult = await pair.waiting.result()
        guard case .accepted(let firstReceipt) = firstResult, case .accepted(let secondReceipt) = secondResult else {
            XCTFail("Both submissions must be accepted")
            return
        }
        XCTAssertEqual(secondReceipt.token.sequence, firstReceipt.token.sequence + 1)
        XCTAssertEqual(pair.host.deliveries, 2)
        XCTAssertEqual(pair.host.value, 2)
        try await pair.engine.close()
    }

    func testCancellationWhileQueuedNeverPreparesOrDeliversCommand() async throws {
        let pair = try await openQueuedPair()
        pair.waiting.task.cancel()
        let queuedResult = await pair.waiting.result()
        pair.host.resumeDelivery()
        XCTAssertEqual(queuedResult, .failure(HistoryFailure(.cancelled, stage: .admission, disposition: .usable)))
        guard case .accepted(let receipt) = await pair.first.result() else {
            XCTFail("First command failed")
            return
        }
        XCTAssertEqual(pair.host.deliveries, 1)
        XCTAssertEqual(try pair.engine.historyPage(limit: 10).count, 1)
        guard case .accepted(let fresh) = await pair.engine.submit(
            HistoryCommand(fingerprint: Data("fresh".utf8), payload: payload(3)))
        else {
            XCTFail("Fresh Command was not accepted after queued cancellation")
            return
        }
        XCTAssertEqual(fresh.token.sequence, receipt.token.sequence + 1)
        try await pair.engine.close()
    }

    func testCloseReturnsQueuedUnstartedCommandWithoutHostDelivery() async throws {
        let pair = try await openQueuedPair()
        let closing = ObservedHistoryTask("Engine closed after draining delivery") {
            do { try await pair.engine.close() } catch {
                XCTFail("Engine could not close: \(error)")
            }
        }
        let queuedResult = await pair.waiting.result()
        pair.host.resumeDelivery()
        XCTAssertEqual(queuedResult, .failure(HistoryFailure(.busy, stage: .admission, disposition: .usable)))
        _ = await closing.result()
        guard case .accepted = await pair.first.result() else {
            XCTFail("Active Command did not survive closure")
            return
        }
        XCTAssertEqual(pair.host.deliveries, 1)
        XCTAssertEqual(pair.host.value, 1)
    }
}

private extension UndoKitTests {
    struct QueuedPair {
        let host: CounterHost
        let engine: HistoryEngine
        let first: ObservedHistoryTask<HistoryResult>
        let waiting: ObservedHistoryTask<HistoryResult>
    }

    // Return only when the host has paused the first delivery and the sole waiting slot is occupied.
    func openQueuedPair(losingReply: Bool = false) async throws -> QueuedPair {
        let directory = try testDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host, limits: HistoryLimits(maxQueueDepth: 1))
        let paused = host.pauseNextDelivery()
        host.loseReplyAfterSave = losingReply
        let first = ObservedHistoryTask("Active Command completed") {
            await engine.submit(HistoryCommand(fingerprint: Data([1]), payload: payload(1)))
        }
        addTeardownBlock {
            await host.resumeDelivery()
            first.task.cancel()
        }
        guard await waitForHistoryTestSignal(paused) else { throw CancellationError() }
        let waiting = await admitWaitingCommand(capacity: HistoryResult.failure, submit: {
            await engine.submit(HistoryCommand(fingerprint: Data([2]), payload: payload(2)))
        })
        return try QueuedPair(host: host, engine: engine, first: first, waiting: XCTUnwrap(waiting))
    }
}
