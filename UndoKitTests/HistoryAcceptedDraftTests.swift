// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit)
import AppKit
import UndoKit
import XCTest

@MainActor final class HistoryAcceptedDraftTests: XCTestCase {
    private enum Request { case commit, submit, undo }

    func testRejectedCommandStillPublishesDraft() async throws {
        try await settle(.submit, rejecting: true)
    }

    func testRejectedUndoStillPublishesDraft() async throws {
        try await settle(.undo, rejecting: true)
    }

    func testDirectCommitRefreshesOnce() async throws {
        try await settle(.commit)
    }

    func testTwoAcceptancesPublishBothRevisions() async throws {
        try await settle(.submit)
    }

    func testPassiveReadFailureStopsDeliveryUntilRecovery() async throws {
        try await settle(.submit, failRead: true)
    }

    func testPassiveReadFailurePreservesExplicitReceipt() async throws {
        try await settle(.commit, failRead: true)
    }

    func testUnchangedPassiveDisplayStillAcquiresNewBaseRevision() async throws {
        try await settle(.submit, rejecting: true, constant: true)
    }

    private func settle(
        _ request: Request, rejecting: Bool = false, failRead: Bool = false, constant: Bool = false
    ) async throws {
        _ = NSApplication.shared
        let fixture = try await NativeFieldTestFixture.open()
        let active = NativeHistoryAppKitTextView()
        let passive = NativeHistoryAppKitTextView()
        let first = try fixture.session.attach(owner: active)
        let second = try fixture.session.attach(owner: passive)
        var refreshes: [String] = []
        var unavailable = failRead
        let upper = HistoryField<String>(
            id: "upper", mappingID: "upper.replace", codec: .json(), commands: fixture.commands,
            read: {
                let snapshot = try fixture.host.snapshot
                if fixture.host.state.revision > 0 {
                    if unavailable {
                        unavailable = false
                        throw CocoaError(.fileReadNoPermission)
                    }
                    refreshes.append(snapshot.value)
                }
                return HistoryFieldSnapshot(
                    value: constant ? "SAME" : snapshot.value.uppercased(), revision: snapshot.revision)
            }, makeCommands: { _, value in [value.lowercased()] })
        _ = try await first.bindAppKit(editors: [(active, fixture.field)])
        _ = try await second.bindAppKit(editors: [(passive, upper)])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = active
        XCTAssertTrue(window.makeFirstResponder(active))
        fixture.host.fieldReadAction = { [weak host = fixture.host] in
            if rejecting && host?.state.revision == 1 { host?.rejectNext = true }
        }
        active.insertText("rain", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(first.hasLiveTransaction)
        let result: HistorySubmissionResult
        switch request {
        case .commit: result = await first.commit()
        case .submit: result = await fixture.commands.submit("wind")
        case .undo: result = await first.undo()
        }
        fixture.host.fieldReadAction = nil
        if rejecting {
            XCTAssertEqual(result, .rejected)
        } else if failRead && request == .submit {
            guard case .unexecuted(let failure) = result else {
                return XCTFail("Dependent delivery must stop on a failed passive read")
            }
            XCTAssertEqual(failure.stage, .admission)
        } else {
            guard case .accepted = result else { return XCTFail("Lost accepted receipt") }
        }
        if failRead {
            XCTAssertTrue(fixture.session.status.isEditingBlocked)
            XCTAssertEqual(fixture.host.state.receipts.count, 1)
            _ = await fixture.session.reconcile()
            XCTAssertEqual(fixture.host.state.receipts.count, 1)
            XCTAssertTrue(fixture.session.status.canUndo)
        }
        let both = request == .submit && !rejecting && !failRead
        XCTAssertEqual(fixture.host.state.revision, both ? 2 : 1)
        XCTAssertEqual(active.string, both ? "wind" : "rain")
        XCTAssertEqual(passive.string, constant ? "SAME" : active.string.uppercased())
        XCTAssertEqual(refreshes, both ? ["rain", "wind"] : ["rain"])
        XCTAssertEqual(fixture.session.status.phase, .ready)
        if rejecting {
            window.contentView = passive
            XCTAssertTrue(window.makeFirstResponder(passive))
            passive.insertText("SNOW", replacementRange: NSRange(location: 0, length: passive.string.utf16.count))
            guard case .accepted = await second.commit() else { return XCTFail("Stale base revision") }
            XCTAssertEqual(fixture.host.state.value, "snow")
        }
        first.disconnect()
        second.disconnect()
        await fixture.close()
    }
}
#endif
