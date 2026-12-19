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
        #if canImport(AppKit)
        verifyLiveUndo(contested, winner, manager)
        #else
        XCTAssertNil(free.delegate)
        XCTAssertIdentical(contested.delegate, delegate)
        XCTAssertEqual(contested.text, "")
        XCTAssertEqual(delegate.textView?(contested, shouldChangeTextIn: NSRange(), replacementText: "x"), true)
        XCTAssertTrue(winner.hasLiveTransaction)
        #endif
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
#endif
