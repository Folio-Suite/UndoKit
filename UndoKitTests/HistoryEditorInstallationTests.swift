// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit) || canImport(UIKit)
import UndoKit
import XCTest

#if canImport(AppKit)
import AppKit
private typealias Editor = NativeHistoryAppKitTextView
#else
import UIKit
private typealias Editor = NativeHistoryTextView
#endif

@MainActor final class HistoryEditorInstallationTests: XCTestCase {
    private func bind(_ attachment: HistoryAttachment, _ editors: [(Editor, HistoryField<String>)]) async throws {
        #if canImport(AppKit)
        _ = try await attachment.bindAppKit(editors: editors)
        #else
        _ = try await attachment.bindUIKit(editors: editors)
        #endif
    }

    func testUnavailableAttachmentRefusesBeforeReadingAndCanRetry() async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let fixture = try await NativeFieldTestFixture.open()
        let view = Editor()
        let attachment = try fixture.session.attach(owner: view)
        var reads = 0
        fixture.host.fieldReadAction = { reads += 1 }
        attachment.isAvailable = false
        do {
            try await bind(attachment, [(view, fixture.field)])
            XCTFail("Unavailable attachment installed an editor")
        } catch let error as HistoryFailure {
            XCTAssertEqual(error.cause, .busy)
            XCTAssertEqual(error.stage, .admission)
            XCTAssertEqual(error.disposition, .usable)
        }
        XCTAssertEqual(reads, 0)
        XCTAssertFalse(attachment.hasLiveTransaction)
        attachment.isAvailable = true
        try await bind(attachment, [(view, fixture.field)])
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        attachment.disconnect()
        await fixture.close()
    }

    func testUnavailableDuringReadDoesNotClaimTheEditorOrField() async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let fixture = try await NativeFieldTestFixture.open()
        let view = Editor()
        let attachment = try fixture.session.attach(owner: view)
        let original = view.undoManager
        let gate = NativeFieldReadGate()
        fixture.host.fieldReadGate = gate
        let pending = Task { try await bind(attachment, [(view, fixture.field)]) }
        await gate.waitUntilStarted()
        attachment.isAvailable = false
        fixture.host.fieldReadGate = nil
        gate.resume()
        do {
            try await pending.value
            XCTFail("Availability changed during installation")
        } catch let error as HistoryFailure {
            XCTAssertEqual(error.cause, .busy)
            XCTAssertEqual(error.stage, .admission)
        }
        XCTAssertIdentical(view.undoManager, original)
        XCTAssertFalse(attachment.hasLiveTransaction)
        #if canImport(UIKit)
        XCTAssertNil(view.delegate)
        #endif
        attachment.isAvailable = true
        var reads = 0
        fixture.host.fieldReadAction = { reads += 1 }
        try await bind(attachment, [(view, fixture.field)])
        XCTAssertEqual(reads, 1, "A failed bind must leave no field registration behind")
        attachment.disconnect()
        await fixture.close()
    }

    #if canImport(AppKit)
    private func verifyLiveUndo(_ contested: Editor, _ winner: HistoryAttachment, _ manager: UndoManager) {
        XCTAssertEqual(contested.string, "")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = contested
        contested.allowsUndo = true
        XCTAssertTrue(window.makeFirstResponder(contested))
        contested.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(winner.hasLiveTransaction)
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        XCTAssertEqual(contested.string, "")
    }
    #else
    private func verifyLiveUndo(_ contested: Editor, _ winner: HistoryAttachment, _ manager: UndoManager) {
        XCTAssertEqual(contested.text, "")
        let admitted = contested.delegate?.textView?(contested, shouldChangeTextIn: NSRange(), replacementText: "x")
        XCTAssertTrue(admitted ?? false)
        contested.insertText("x")
        XCTAssertTrue(winner.hasLiveTransaction)
        XCTAssertEqual(contested.text, "x")
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        XCTAssertEqual(contested.text, "")
    }
    #endif

    func testFirstCompletedBindingKeepsRouteAfterLosingBatchDisconnects() async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let fixture = try await NativeFieldTestFixture.open()
        let free = Editor()
        let contested = Editor()
        let original = free.undoManager
        let loser = try fixture.session.attach(owner: free)
        let winner = try fixture.session.attach(owner: contested)
        let gate = NativeFieldReadGate()
        let notes = HistoryField<String>(
            id: "notes", mappingID: "notes.replace", codec: .json(), commands: fixture.commands,
            read: {
                await gate.pause()
                return HistoryFieldSnapshot(value: "losing value", revision: Data())
            }, makeCommands: { _, value in [value] })
        let pending = Task { try await bind(loser, [(free, notes), (contested, notes)]) }
        await gate.waitUntilStarted()
        try await bind(winner, [(contested, fixture.field)])
        let manager = try XCTUnwrap(contested.undoManager)
        #if canImport(UIKit)
        let delegate = try XCTUnwrap(contested.delegate)
        #endif
        gate.resume()
        do {
            try await pending.value
            XCTFail("A suspended binding took ownership of an occupied editor")
        } catch let error as HistoryFailure {
            XCTAssertEqual(error.cause, .invalidInput)
        }
        XCTAssertIdentical(free.undoManager, original)
        loser.disconnect()
        XCTAssertIdentical(contested.undoManager, manager)
        #if canImport(UIKit)
        XCTAssertNil(free.delegate)
        XCTAssertIdentical(contested.delegate, delegate)
        #endif
        verifyLiveUndo(contested, winner, manager)
        await fixture.session.waitForNativeOperations()
        XCTAssertEqual(fixture.host.deliveryCount, 0)
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        XCTAssertEqual(fixture.host.state.revision, 0)
        let retry = try fixture.session.attach(owner: free)
        try await bind(retry, [(free, fixture.field)])
        retry.disconnect()
        winner.disconnect()
        await fixture.close()
    }

    func testCancelledInstallationLeavesNativeRouteAndAttachmentFree() async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let fixture = try await NativeFieldTestFixture.open()
        let view = Editor()
        let original = view.undoManager
        let attachment = try fixture.session.attach(owner: view)
        let gate = NativeFieldReadGate()
        fixture.host.fieldReadGate = gate
        let pending = Task { try await bind(attachment, [(view, fixture.field)]) }
        await gate.waitUntilStarted()
        pending.cancel()
        fixture.host.fieldReadGate = nil
        gate.resume()
        do {
            try await pending.value
            XCTFail("Cancelled binding claimed the presentation")
        } catch is CancellationError {}
        XCTAssertIdentical(view.undoManager, original)
        try await bind(attachment, [(view, fixture.field)])
        attachment.disconnect()
        await fixture.close()
    }

    func testHostEditorCancelledDuringReadDoesNotRenderOrConsumeTheAttachment() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let attachment = try fixture.session.attach(owner: NSObject())
        let gate = NativeFieldReadGate()
        fixture.host.fieldReadGate = gate
        var renders: [String] = []
        func install() async throws -> HistoryFieldBinding<String> {
            try await attachment.bindField(
                fixture.field, liveUndoManager: UndoManager(), capture: { ("", false) },
                render: { renders.append($0) }, retireLiveEdits: {})
        }
        let pending = Task { try await install() }
        await gate.waitUntilStarted()
        pending.cancel()
        fixture.host.fieldReadGate = nil
        gate.resume()
        do {
            _ = try await pending.value
            XCTFail("Cancelled binding captured a host editor")
        } catch is CancellationError {}
        XCTAssertTrue(renders.isEmpty)
        _ = try await install()
        XCTAssertEqual(renders, [""])
        attachment.disconnect()
        await fixture.close()
    }
}

// Synchronous checkpoint observers can run on either side of publication.
extension HistoryEditorInstallationTests {
    func testFailedRegistrationCannotEditAnExistingField() async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let fixture = try await NativeFieldTestFixture.open()
        let original = Editor()
        let incoming = Editor()
        let owner = try fixture.session.attach(owner: original)
        try await bind(owner, [(original, fixture.field)])
        let attempt = try fixture.session.attach(owner: incoming)
        let center = NotificationCenter.default
        let interrupt: @MainActor @Sendable () -> Void = {
            guard attempt.isAvailable else { return }
            #if canImport(AppKit)
            let admitted = incoming.shouldChangeText(in: NSRange(), replacementString: "x")
            #else
            let admitted = incoming.delegate?.textView?(
                incoming, shouldChangeTextIn: NSRange(), replacementText: "x") == true
            #endif
            XCTAssertFalse(admitted)
            XCTAssertFalse(attempt.hasLiveTransaction)
            attempt.isAvailable = false
        }
        let observer = center.addObserver(
            forName: .NSUndoManagerCheckpoint, object: attempt.undoManager, queue: nil
        ) { _ in
            MainActor.assumeIsolated { interrupt() }
        }
        do {
            try await bind(attempt, [(incoming, fixture.field)])
            XCTFail("An unavailable presentation bound an editor")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        center.removeObserver(observer)
        XCTAssertFalse(fixture.session.status.isEditingBlocked)
        XCTAssertFalse(fixture.session.status.requiresDraftDecision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try fixture.journalURL().path))
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        attempt.isAvailable = true
        try await bind(attempt, [(incoming, fixture.field)])
        attempt.disconnect()
        owner.disconnect()
        await fixture.close()
    }

    func testFailedRestorationCannotAuthorizeDiscard() async throws {
        try await disconnectDuringRestoration(at: 1)
    }

    func testDisconnectAfterRestorationDoesNotTurnSuccessIntoFailure() async throws {
        try await disconnectDuringRestoration(at: 2)
    }

    private func disconnectDuringRestoration(at checkpointNumber: Int) async throws {
        #if canImport(AppKit)
        _ = NSApplication.shared
        #endif
        let first = try await NativeFieldTestFixture.open()
        let (previous, adapter) = try await first.adapter()
        try adapter.change("journal", composing: true)
        await first.session.close()
        previous.disconnect()
        let fixture = try await first.reopen()
        let url = try fixture.journalURL()
        let original = try Data(contentsOf: url)
        let presenting = try fixture.session.attach(owner: NSObject())
        let center = NotificationCenter.default
        var count = 0
        let checkpoint: @MainActor @Sendable () -> Void = {
            count += 1
            if count == checkpointNumber { presenting.disconnect() }
        }
        let observer = center.addObserver(forName: .NSUndoManagerCheckpoint, object: presenting.undoManager,
                                          queue: nil) { _ in
            MainActor.assumeIsolated { checkpoint() }
        }
        let editor = Editor()
        do {
            try await bind(presenting, [(editor, fixture.field)])
            XCTAssertEqual(checkpointNumber, 2, "A failed installation reported success")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(checkpointNumber, 1, "Disconnection after publication reversed success")
            XCTAssertEqual(failure.cause, .identityConflict)
            let other = try fixture.session.attach(owner: NSObject())
            guard case .unexecuted = await other.discardDraft() else {
                XCTFail("A failed binding granted discard authority")
                await fixture.close()
                return
            }
            XCTAssertEqual(try Data(contentsOf: url), original)
            other.disconnect()
        }
        center.removeObserver(observer)
        XCTAssertGreaterThanOrEqual(count, checkpointNumber)
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        let (next, restored) = try await fixture.adapter()
        XCTAssertEqual(restored.value, "journal")
        next.disconnect()
        await fixture.close()
    }
}
#endif
