// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryDeliveryCoverageTests: XCTestCase {
    func testAlreadyCancelledSubmissionCanBeRetriedWithoutAnEarlierDelivery() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("Host.json"))
        let engine = try await open(directory, host: host)
        let command = HistoryCommand(fingerprint: Data([7]), payload: payload(7))

        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await engine.submit(command)
        }
        let cancelled = await attempt.value
        XCTAssertEqual(cancelled, .failure(HistoryFailure(.cancelled, stage: .admission, disposition: .usable)))
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertFalse(engine.snapshot.hasPending)

        guard case .accepted = await engine.submit(command) else {
            XCTFail("Cancellation before admission consumed the Command identity")
            return
        }
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 7)
        try await engine.close()
    }

    func testInvalidIntentDoesNotConsumeCommandIdentity() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("Host.json"))
        let engine = try await open(directory, host: host)
        let invalid = HistoryCommand(fingerprint: Data(), payload: payload(7))

        let refusal = await engine.submit(invalid)
        XCTAssertEqual(refusal, .failure(HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)))
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertFalse(engine.snapshot.canUndo)

        let corrected = HistoryCommand(id: invalid.id, fingerprint: Data([7]), payload: payload(7))
        guard case .accepted = await engine.submit(corrected) else {
            XCTFail("Corrected intent could not use the identity refused at admission")
            return
        }
        XCTAssertEqual(host.value, 7)
        XCTAssertTrue(engine.snapshot.canUndo)
        try await engine.close()
    }

    func testStoreCapacityRefusesNewIntentButReturnsExistingReceipt() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let host = try CounterHost(url: directory.appendingPathComponent("Host.json"))
        let scope = UUID(), identity = UUID()
        let engine = try await HistoryEngine.open(
            at: url, scope: scope, workingIdentity: identity, mode: .create, host: host)
        let command = HistoryCommand(fingerprint: Data([7]), payload: payload(7))
        guard case .accepted(let receipt) = await engine.submit(command) else {
            XCTFail("Could not establish an accepted Command")
            return
        }
        try await engine.close()

        let restricted = try await HistoryEngine.open(
            at: url, scope: scope, workingIdentity: identity, mode: .existing, host: host,
            limits: HistoryLimits(maxStoreBytes: 1_048_576))
        let refusal = await restricted.submit(HistoryCommand(fingerprint: Data([8]), payload: payload(8)))
        XCTAssertEqual(refusal, .failure(HistoryFailure(.capacity, stage: .admission, disposition: .usable)))
        let retry = await restricted.submit(command)
        XCTAssertEqual(retry, .accepted(receipt))
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 7)
        try await restricted.close()
    }

    func testRecordingOffReservesCapacityForNewEffectsWhileExistingGroupCanUndoAndRedo() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("Host.json"))
        let engine = try await open(directory, host: host,
                                    limits: HistoryLimits(maxPayloadBytes: 8, maxUndoGroups: 2))
        try engine.setRecording(.off)
        guard case .accepted = await engine.submit(HistoryCommand(fingerprint: Data([7]), payload: payload(7))) else {
            XCTFail("The empty session could not accept its first Command")
            return
        }
        let refusal = await engine.submit(HistoryCommand(fingerprint: Data([8]), payload: payload(8)))
        XCTAssertEqual(refusal, .failure(HistoryFailure(.capacity, stage: .admission, disposition: .usable)))
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 7)

        guard case .accepted = await engine.undo() else {
            XCTFail("Session capacity prevented Undo of the existing group")
            return
        }
        XCTAssertEqual(host.value, 0)
        guard case .accepted = await engine.redo() else {
            XCTFail("Session capacity prevented Redo of the existing group")
            return
        }
        XCTAssertEqual(host.value, 7)
        XCTAssertEqual(host.deliveries, 3)
        try await engine.close()
    }

    func testReconciliationRefusesAnActiveDeliveryAndLaterUsesItsRejectionReceipt() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = try CounterHost(url: directory.appendingPathComponent("Host.json"))
        let engine = try await open(directory, host: host)
        host.rejectNext = true
        host.loseReplyAfterSave = true
        let paused = host.pauseNextDelivery()
        let command = HistoryCommand(fingerprint: Data([7]), payload: payload(7))
        let submission = ObservedHistoryTask("Paused delivery completed") { await engine.submit(command) }
        defer { host.resumeDelivery() }
        guard await waitForHistoryTestSignal(paused) else { return }

        let busy = await engine.reconcile()
        XCTAssertEqual(busy, .failure(HistoryFailure(.busy, stage: .reconciliation, disposition: .usable)))
        host.resumeDelivery()
        let uncertain = await submission.result()
        XCTAssertEqual(uncertain,
                       .failure(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended)))
        XCTAssertTrue(engine.snapshot.isSuspended)

        let reconciled = await engine.reconcile()
        XCTAssertEqual(reconciled, .rejected)
        XCTAssertFalse(engine.snapshot.isSuspended)
        let retry = await engine.submit(command)
        XCTAssertEqual(retry, .rejected)
        XCTAssertEqual(host.deliveries, 1)
        XCTAssertEqual(host.value, 0)
        XCTAssertFalse(engine.snapshot.canUndo)
        try await engine.close()
    }

    private func open(_ directory: URL, host: CounterHost, limits: HistoryLimits = HistoryLimits())
        async throws -> HistoryEngine {
        try await HistoryEngine.open(
            at: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, host: host, limits: limits)
    }
}
