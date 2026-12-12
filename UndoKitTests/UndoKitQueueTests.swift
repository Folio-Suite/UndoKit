// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension UndoKitTests {
    func testUncertainHeadReturnsFollowersUnexecutedAndNeverReplaysThem() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host, limits: HistoryLimits(maxQueueDepth: 1))
        let paused = host.pauseNextDelivery()
        host.loseReplyAfterSave = true
        let first = ObservedHistoryTask("Active Command reported loss of its reply") {
            await engine.submit(HistoryCommand(fingerprint: Data([1]), payload: payload(1)))
        }
        defer { host.resumeDelivery(); first.task.cancel() }
        guard await waitForHistoryTestSignal(paused),
            let follower = await admitWaitingCommand(capacity: HistoryResult.failure, submit: {
                await engine.submit(HistoryCommand(fingerprint: Data([2]), payload: payload(2)))
            })
        else { return }
        host.resumeDelivery()
        let activeResult = await first.result()
        let followerResult = await follower.result()
        XCTAssertEqual(
            activeResult, .failure(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)))
        XCTAssertEqual(
            followerResult, .failure(HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)))
        guard case .accepted = await engine.reconcile() else {
            XCTFail("Receipt must reconcile")
            return
        }
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 1)
        XCTAssertEqual(try engine.historyPage(limit: 10).count, 1)
        try await engine.close()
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
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host, limits: HistoryLimits(maxQueueDepth: 1)
        )
        let paused = host.pauseNextDelivery()
        let first = ObservedHistoryTask("First Command accepted") {
            await engine.submit(HistoryCommand(fingerprint: Data("first".utf8), payload: payload(1)))
        }
        defer { host.resumeDelivery(); first.task.cancel() }
        guard await waitForHistoryTestSignal(paused),
            let second = await admitWaitingCommand(capacity: HistoryResult.failure, submit: {
                await engine.submit(HistoryCommand(fingerprint: Data("second".utf8), payload: payload(2)))
            })
        else { return }
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertTrue(engine.snapshot.hasPending)
        host.resumeDelivery()
        let firstResult = await first.result()
        let secondResult = await second.result()
        guard case .accepted(let firstReceipt) = firstResult, case .accepted(let secondReceipt) = secondResult else {
            XCTFail("Both submissions must be accepted")
            return
        }
        XCTAssertEqual(secondReceipt.token.sequence, firstReceipt.token.sequence + 1)
        XCTAssertEqual(host.deliveries, 2)
        XCTAssertEqual(host.value, 2)
        try await engine.close()
    }

    func testCancellationWhileQueuedNeverPreparesOrDeliversCommand() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host, limits: HistoryLimits(maxQueueDepth: 1)
        )
        let paused = host.pauseNextDelivery()
        let first = ObservedHistoryTask("Active Command accepted after queued cancellation") {
            await engine.submit(HistoryCommand(fingerprint: Data("first".utf8), payload: payload(1)))
        }
        defer { host.resumeDelivery(); first.task.cancel() }
        guard await waitForHistoryTestSignal(paused),
            let queued = await admitWaitingCommand(capacity: HistoryResult.failure, submit: {
                await engine.submit(HistoryCommand(fingerprint: Data("cancel".utf8), payload: payload(2)))
            })
        else { return }
        queued.task.cancel()
        let queuedResult = await queued.result()
        host.resumeDelivery()
        XCTAssertEqual(queuedResult, .failure(HistoryFailure(.cancelled, stage: .admission, disposition: .usable)))
        guard case .accepted(let receipt) = await first.result() else {
            XCTFail("First command failed")
            return
        }
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(try engine.historyPage(limit: 10).count, 1)
        guard case .accepted(let fresh) = await engine.submit(
            HistoryCommand(fingerprint: Data("fresh".utf8), payload: payload(3)))
        else {
            XCTFail("Fresh Command was not accepted after queued cancellation")
            return
        }
        XCTAssertEqual(fresh.token.sequence, receipt.token.sequence + 1)
        try await engine.close()
    }

    func testCloseReturnsQueuedUnstartedCommandWithoutHostDelivery() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let engine = try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: UUID(), mode: .create, host: host, limits: HistoryLimits(maxQueueDepth: 1)
        )
        let paused = host.pauseNextDelivery()
        let first = ObservedHistoryTask("Active Command drained during close") {
            await engine.submit(HistoryCommand(fingerprint: Data("first".utf8), payload: payload(1)))
        }
        defer { host.resumeDelivery(); first.task.cancel() }
        guard await waitForHistoryTestSignal(paused),
            let queued = await admitWaitingCommand(capacity: HistoryResult.failure, submit: {
                await engine.submit(HistoryCommand(fingerprint: Data("queued".utf8), payload: payload(2)))
            })
        else { return }
        let closing = ObservedHistoryTask("Engine closed after draining delivery") {
            do { try await engine.close() } catch {
                XCTFail("Engine could not close: \(error)")
            }
        }
        let queuedResult = await queued.result()
        host.resumeDelivery()
        XCTAssertEqual(queuedResult, .failure(HistoryFailure(.busy, stage: .admission, disposition: .usable)))
        _ = await closing.result()
        guard case .accepted = await first.result() else {
            XCTFail("Active Command did not survive closure")
            return
        }
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 1)
    }
}
