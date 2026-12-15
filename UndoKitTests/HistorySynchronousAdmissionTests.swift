// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistorySynchronousAdmissionTests: XCTestCase {
    private func assertBusy(_ session: HistorySession, in folder: URL,
                            file: StaticString = #filePath, line: UInt = #line) {
        let destination = folder.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try session.advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            XCTFail("Writer ran before the store was settled", file: file, line: line)
        }, file: file, line: line) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy, file: file, line: line)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), file: file, line: line)
    }

    private func sibling(of first: NativeFieldTestFixture) async throws -> HistorySession {
        let second = await first.sessions.open(configuration: HistorySessionConfiguration(
            historyURL: first.root.appendingPathComponent("History.sqlite"), scope: UUID(),
            workingIdentity: first.host.working, mode: .existing, scopeMode: .create),
            lease: SessionTestLease(), operations: [try sessionTestOperation(SessionTestHost()).erased])
        XCTAssertEqual(second.status.phase, .ready)
        return second
    }

    func testUnknownUndoRegistrationDuringHostWriteBlocksPublicationAcrossScopes() async throws {
        let first = try await NativeFieldTestFixture.open()
        let second = try await sibling(of: first)
        let attachment = try second.attach(owner: self)
        let destination = first.root.appendingPathComponent("Invalidated.sqlite")
        let advanced = first.session.advanced
        XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            attachment.undoManager.registerUndo(withTarget: NSObject()) { _ in }
        }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy) }
        XCTAssertTrue(attachment.status.isEditingBlocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try await attachment.reconcileNativeRegistrations()
        try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        attachment.disconnect()
        await second.close()
        await first.close()
    }

    func testEveryScopeMustBePresentWithLiveEditsAndDraftDecisionsSettled() async throws {
        let first = try await NativeFieldTestFixture.open()
        let (attachment, editor) = try await first.adapter()
        let second = try await sibling(of: first)
        try editor.change("preserve this edit", composing: true)
        assertBusy(first.session, in: first.root)
        assertBusy(second, in: first.root)
        await first.session.close()
        attachment.disconnect()
        // The closed scope can still have a draft outside the history database.
        assertBusy(second, in: first.root)
        let recovered = try await first.reopen()
        XCTAssertTrue(recovered.session.status.requiresDraftDecision)
        assertBusy(recovered.session, in: first.root)
        assertBusy(second, in: first.root)
        let (restored, control) = try await recovered.adapter()
        XCTAssertEqual(control.value, "preserve this edit")
        assertAccepted(await restored.retryDraft())

        let destination = first.root.appendingPathComponent("Both.sqlite")
        try second.advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            XCTAssertThrowsError(try control.change("blocked")) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
            }
            XCTAssertThrowsError(try recovered.session.advanced.setRecording(.off)) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        try control.change("next edit")
        assertAccepted(await recovered.session.settleEditing())
        XCTAssertEqual(first.host.state.value, "next edit")
        restored.disconnect()
        await second.close()
        await recovered.close()
    }
}

extension HistorySynchronousAdmissionTests {
    func testCaptureDoesNotWaitForDeliveryReconciliationOrMaintenance() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let session = fixture.session
        let paused = fixture.host.pauseDelivery()
        fixture.host.loseNextReply = true
        let edit = ObservedHistoryTask("Host lost its reply") { await fixture.commands.submit("one") }
        defer { edit.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else {
            fixture.host.resume()
            return
        }
        // Each suspended operation can only resume after the synchronous call has returned.
        assertBusy(session, in: fixture.root)
        fixture.host.resume()
        guard case .unresolved? = await edit.result() else {
            XCTFail("Expected an unresolved receipt")
            return
        }
        assertBusy(session, in: fixture.root)
        let gate = NativeFieldReadGate()
        fixture.host.outcomeGate = gate
        let recovery = Task { await session.reconcile() }
        await gate.waitUntilStarted()
        assertBusy(session, in: fixture.root)
        gate.resume()
        guard case .accepted? = await recovery.value else {
            XCTFail("The saved receipt was lost")
            return
        }
        XCTAssertEqual(fixture.host.state.revision, 1)
        let asyncCopy = fixture.root.appendingPathComponent("Async.sqlite")
        try await session.advanced.withCoordinatedCopy(to: asyncCopy) { _ in
            self.assertBusy(session, in: fixture.root)
        }
        let retry = fixture.root.appendingPathComponent("Retry.sqlite")
        try session.advanced.withSynchronousCoordinatedCopy(to: retry) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: retry.path))
        await session.close()
        assertBusy(session, in: fixture.root)
        await fixture.close()
    }
}

extension HistorySynchronousAdmissionTests {
    #if DEBUG
    func testSynchronousDatabaseFailureAfterHostCaptureLeavesOriginalUsable() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let advanced = fixture.session.advanced
        assertAccepted(await fixture.commands.submit("saved"))
        let before = try advanced.readIdentity()
        let url = fixture.root.appendingPathComponent("Copy.sqlite")
        let host = fixture.root.appendingPathComponent("Domain.json")
        let staged = fixture.root.appendingPathComponent("Staged.json")
        let original = try Data(contentsOf: host)
        try HistoryStore.$failCopyAfterCreation.withValue(true) {
            XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: url) { _ in
                try FileManager.default.copyItem(at: host, to: staged)
            }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .storage) }
        }
        XCTAssertEqual(try Data(contentsOf: staged), original)
        XCTAssertEqual(try Data(contentsOf: host), original)
        XCTAssertEqual(try advanced.readIdentity(), before)
        for suffix in ["", "-wal", "-shm", "-journal"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + suffix))
        }
        try FileManager.default.removeItem(at: staged)
        try advanced.withSynchronousCoordinatedCopy(to: url) { _ in
            try FileManager.default.copyItem(at: host, to: staged)
        }
        assertAccepted(await fixture.session.undo())
        await fixture.close()
    }

    #endif

    func testOccupiedArtifactsBeforeAndDuringCaptureArePreserved() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let advanced = fixture.session.advanced
        let destination = fixture.root.appendingPathComponent("Copy.sqlite")
        let bytes = Data("occupied".utf8)
        let manager = FileManager.default
        let owner = destination.appendingPathExtension("owner")
        try bytes.write(to: owner)
        XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            XCTFail("Called writer despite an existing owner")
        }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict) }
        XCTAssertEqual(try Data(contentsOf: owner), bytes)
        XCTAssertFalse(manager.fileExists(atPath: destination.path))
        try manager.removeItem(at: owner)
        let journal = URL(fileURLWithPath: destination.path + "-wal")
        XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            try bytes.write(to: journal)
        }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict) }
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
        XCTAssertFalse(manager.fileExists(atPath: destination.path))
        try manager.removeItem(at: journal)
        try manager.createSymbolicLink(atPath: journal.path, withDestinationPath: "missing")
        XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            XCTFail("Followed a dangling symbolic link")
        }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict) }
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: journal.path), "missing")
        try manager.removeItem(at: journal)
        try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in }
        XCTAssertTrue(manager.fileExists(atPath: destination.path))
        await fixture.close()
    }
}

extension HistorySynchronousAdmissionTests {
    func testReservedCommandBlocksCaptureBeforeDelivery() async throws {
        let folder = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = XCTestExpectation(description: "Background encoder holds admission")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let codec = HistoryCodec<Int>(identifier: "slow", encode: { value in
            started.fulfill()
            release.wait()
            return try JSONEncoder().encode(value)
        }, decode: { try JSONDecoder().decode(Int.self, from: $0) })
        let host = SessionTestHost()
        let operation = try sessionTestOperation(host, codec: codec)
        let owners = HistorySessions()
        let session = await owners.open(configuration: applicationConfig(folder), lease: SessionTestLease(),
                                        operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let edit = ObservedHistoryTask("Reserved edit accepted") { await commands.submit(8) }
        defer { edit.task.cancel() }
        guard await waitForHistoryTestSignal(started) else { return }
        assertBusy(session, in: folder)
        release.signal()
        if let result = await edit.result() { assertAccepted(result) }
        let delivered = await host.delivered()
        XCTAssertEqual(delivered, [8])
        await session.close()
    }

    func testCancelledAdmissionDoesNotStrandTheStore() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let url = fixture.root.appendingPathComponent("Cancelled.sqlite")
        let advanced = fixture.session.advanced
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try advanced.withSynchronousCoordinatedCopy(to: url) { _ in XCTFail("Cancelled writer ran") }
        }
        do {
            try await cancelled.value
            XCTFail("Cancelled capture succeeded")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .cancelled) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try advanced.withSynchronousCoordinatedCopy(to: url) { _ in }
        await fixture.close()
    }
}

extension HistorySynchronousAdmissionTests {
    func testAsyncCopyStillAcceptsReleasedOwnerAtAReusedPath() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let destination = fixture.root.appendingPathComponent("Reusable.sqlite")
        let advanced = fixture.session.advanced
        try await advanced.withCoordinatedCopy(to: destination) { _ in }
        let copy = try await HistoryStore.open(at: destination, workingIdentity: UUID(),
            mode: .independentCopy(sourceWorkingIdentity: fixture.host.working))
        try await copy.close()
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm", "-journal"] where manager.fileExists(atPath: destination.path + suffix) {
            try manager.removeItem(atPath: destination.path + suffix)
        }
        XCTAssertTrue(manager.fileExists(atPath: destination.appendingPathExtension("owner").path))
        try await advanced.withCoordinatedCopy(to: destination) { url in
            XCTAssertTrue(manager.fileExists(atPath: url.path))
        }
        await fixture.close()
    }
}
