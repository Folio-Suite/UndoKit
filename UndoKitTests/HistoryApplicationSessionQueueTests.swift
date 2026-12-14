// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension HistoryApplicationSessionTests {
    // Let the second encoder finish first. Host delivery must still follow the order of the reservations.
    func testDelayedBackgroundEncodingPreservesReservationOrder() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = XCTestExpectation(description: "First Command entered its background encoder")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let fastEncoded = XCTestExpectation(description: "Second Command finished encoding")
        let slowCodec = HistoryCodec<Int>(
            identifier: "slow-int",
            encode: { value in
                started.fulfill()
                release.wait()
                return try JSONEncoder().encode(value)
            }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let fastCodec = HistoryCodec<Int>(
            identifier: "fast-int",
            encode: { value in
                defer { fastEncoded.fulfill() }
                return try JSONEncoder().encode(value)
            }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let log = SessionDeliveryLog()
        let owners = HistorySessions()
        let slow = try sessionTestOperation(SessionTestHost(log: log), codec: slowCodec)
        let fast = try HistoryOperation(
            operation: "session.fast", commandCodec: fastCodec,
            effectCodec: HistoryCodec<Int>.json(), handler: SessionMainHost(log: log),
            fingerprint: { try JSONEncoder().encode($0) })
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(),
            operations: [slow.erased, fast.erased])
        let slowHandle = try session.commands(for: slow)
        let fastHandle = try session.commands(for: fast)
        let first = ObservedHistoryTask("First Command accepted after its encoder returns") {
            await slowHandle.submit(1)
        }
        defer { first.task.cancel() }
        guard await waitForHistoryTestSignal(started) else { return }
        let second = ObservedHistoryTask("Second Command accepted after its predecessor") { await fastHandle.submit(2) }
        defer { second.task.cancel() }
        guard await waitForHistoryTestSignal(fastEncoded) else { return }
        XCTAssertTrue(log.values.isEmpty)
        XCTAssertEqual(session.status.phase, .busy)
        release.signal()
        if let result = await first.result() { assertAccepted(result) }
        if let result = await second.result() { assertAccepted(result) }
        XCTAssertEqual(log.values, [1, 2])
        XCTAssertEqual(try session.advanced.historyPage(limit: 3).count, 2)
        XCTAssertTrue(session.status.canUndo)
        await session.close()
    }

    func testCancellingEncodingCompletesBeforeEncoderReturnsAndNeverDeliversLateValue() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = XCTestExpectation(description: "Cancellable Command entered its encoder")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let lateEncoding = XCTestExpectation(description: "Cancelled encoder completed late")
        let codec = HistoryCodec<Int>(
            identifier: "cancellable-int",
            encode: { value in
                if value == 1 {
                    started.fulfill()
                    release.wait()
                    lateEncoding.fulfill()
                }
                return try JSONEncoder().encode(value)
            }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let owners = HistorySessions()
        let host = SessionTestHost()
        let operation = try sessionTestOperation(host, codec: codec)
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let first = ObservedHistoryTask("Cancellation completed while the encoder was still blocked") {
            await commands.submit(1)
        }
        defer { first.task.cancel() }
        guard await waitForHistoryTestSignal(started) else { return }
        first.task.cancel()
        let cancelled = await first.result()
        release.signal()
        guard await waitForHistoryTestSignal(lateEncoding) else { return }
        XCTAssertEqual(cancelled, .unexecuted(HistoryFailure(.cancelled, stage: .admission, disposition: .usable)))
        assertAccepted(await commands.submit(2))
        let delivered = await host.delivered()
        let receipts = await host.receiptCount()
        XCTAssertEqual(delivered, [2])
        XCTAssertEqual(receipts, 1)
        XCTAssertTrue(session.status.canUndo)
        await session.close()
    }

    // Only the first intent reached the host. Resolving its receipt cannot authorize a second edit.
    func testUncertaintyCompletesQueuedIntentUnexecutedAndReconciliationDoesNotReplayIt() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let host = SessionTestHost()
        let followerEncoding = XCTestExpectation(description: "Queued Command entered its encoder")
        let codec = HistoryCodec<Int>(
            identifier: "queued-int",
            encode: { value in
                if value == 2 { followerEncoding.fulfill() }
                return try JSONEncoder().encode(value)
            }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let operation = try sessionTestOperation(host, codec: codec)
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let paused = XCTestExpectation(description: "Host saved the active Command before losing its reply")
        await host.pauseNextAndLoseReply(signaling: paused)
        let first = ObservedHistoryTask("Active Command reported loss of its reply") { await commands.submit(1) }
        defer { first.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else {
            await host.resume()
            return
        }
        let second = ObservedHistoryTask("Queued Command reported that it did not execute") { await commands.submit(2) }
        defer { second.task.cancel() }
        let followerIsWaiting = await waitForHistoryTestSignal(followerEncoding)
        await host.resume()
        guard followerIsWaiting else { return }
        let activeResult = await first.result()
        let followerResult = await second.result()
        XCTAssertEqual(
            activeResult, .unresolved(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)))
        XCTAssertEqual(
            followerResult, .unexecuted(HistoryFailure(.unresolved, stage: .admission, disposition: .suspended)))
        guard case .accepted = await session.reconcile() else {
            XCTFail("The host's saved receipt did not reconcile")
            return
        }
        let afterRecovery = await host.delivered()
        XCTAssertEqual(afterRecovery, [1])
        assertAccepted(await commands.submit(3))
        let afterFresh = await host.delivered()
        XCTAssertEqual(afterFresh, [1, 3])
        await session.close()
    }

    func testActorLocalEncodingFailureCannotMaskGenerationRetirement() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entered = XCTestExpectation(description: "Local codec started")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let codec = HistoryCodec<Int>(
            identifier: "local-int",
            encode: { value in
                if value == 1 {
                    entered.fulfill()
                    release.wait()
                    throw CocoaError(.coderInvalidValue)
                }
                return try JSONEncoder().encode(value)
            }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let owners = HistorySessions()
        let host = SessionTestHost()
        let operation = try HistoryLocalOperation(
            operation: "local.int", commandCodec: codec, effectCodec: .json(),
            handler: host, fingerprint: { try JSONEncoder().encode($0) })
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let retired = try session.localCommands(for: operation)
        let submission = ObservedHistoryTask("Outstanding codec returned after generation retirement") {
            await host.submit(1, using: retired)
        }
        defer { submission.task.cancel() }
        guard await waitForHistoryTestSignal(entered) else { return }
        _ = try session.advanced.clearHistory(adopting: HistoryPayload(family: "baseline", data: Data([0])))
        release.signal()
        let result = await submission.result()
        XCTAssertEqual(result, .unexecuted(HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)))
        XCTAssertFalse(session.status.canUndo)
        let fresh = try session.localCommands(for: operation)
        assertAccepted(await host.submit(2, using: fresh))
        let values = await host.delivered()
        let receipts = await host.receiptCount()
        XCTAssertEqual(values, [2])
        XCTAssertEqual(receipts, 1)
        XCTAssertTrue(session.status.canUndo)
        await session.close()
    }

    func testActorLocalMutableIntentFreezesBeforeSuspensionAndRejectsDifferentHandler() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let frozen = DispatchSemaphore(value: 0)
        let codec = HistoryCodec<SessionLocalBox>(
            identifier: "local.box",
            encode: { box in
                let encoded = Data(String(box.value).utf8)
                frozen.signal()
                return encoded
            },
            decode: { bytes in
                guard let text = String(bytes: bytes, encoding: .utf8), let value = Int(text) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                return SessionLocalBox(value)
            })
        let host = SessionLocalHost()
        let operation = try HistoryLocalOperation(
            operation: "local.box", commandCodec: codec,
            effectCodec: codec, handler: host,
            fingerprint: { Data($0.map { String($0.value) }.joined(separator: ",").utf8) })
        let owners = HistorySessions()
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let commands = try session.localCommands(for: operation)
        let submission = Task { await host.send(commands) }
        await Task.detached { waitForSessionSemaphore(frozen) }.value
        await host.mutate()
        assertAccepted(await submission.value)
        let delivered = await host.delivered()
        XCTAssertEqual(delivered, [4])
        let differentHost = SessionLocalHost()
        guard case .unexecuted(let conflict) = await differentHost.send(commands) else {
            XCTFail("Different handler used a bound local handle")
            return
        }
        XCTAssertEqual(conflict.cause, .identityConflict)
        _ = try session.advanced.clearHistory(adopting: HistoryPayload(family: "baseline", data: Data([0])))
        guard case .unexecuted(let retired) = await host.send(commands) else {
            XCTFail("Retired local handle executed")
            return
        }
        XCTAssertEqual(retired.cause, .identityConflict)
        await session.close()
    }
}
