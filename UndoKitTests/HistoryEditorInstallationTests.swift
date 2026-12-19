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
        XCTAssertTrue(view.undoManager === original)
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
}
#endif
