// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit)
import AppKit
import UndoKit
import XCTest

@MainActor final class HistoryAcceptedDraftTests: XCTestCase {
    func testDiscardCannotClearFailedRefresh() async throws {
        let pair = try await Editors.open()
        pair.failPassiveRead = true
        guard case .unexecuted = await pair.fixture.commands.submit("wind") else {
            XCTFail("Delivered dependent request")
            await pair.close()
            return
        }
        XCTAssertTrue(pair.fixture.session.status.isEditingBlocked)
        if case .unexecuted = await pair.second.discardDraft() {
            XCTAssertEqual(pair.fixture.host.deliveryCount, 1)
        } else {
            XCTFail("An empty discard reported recovery")
        }
        XCTAssertTrue(pair.fixture.session.status.isEditingBlocked, "Discard cleared a failed read")
        await pair.recover()
        await pair.close()
    }

    func testLostReplyPublishesRecoveredDraftOnlyOnce() async throws {
        try await verifyRecoveredDraft(failFirstRefresh: false)
    }

    func testRetryFinishesAFailedPassiveReadAfterReconciliation() async throws {
        try await verifyRecoveredDraft(failFirstRefresh: true)
    }

    private func verifyRecoveredDraft(failFirstRefresh: Bool) async throws {
        let pair = try await Editors.open()
        pair.fixture.host.loseNextReply = true
        guard case .unresolved = await pair.first.commit() else {
            XCTFail("Expected lost reply")
            await pair.close()
            return
        }
        pair.failPassiveRead = failFirstRefresh
        let recovered = await pair.fixture.session.reconcile()
        guard case .accepted(let receipt) = recovered else {
            XCTFail("Expected the original receipt")
            await pair.close()
            return
        }
        XCTAssertEqual(pair.passive.string, failFirstRefresh ? "" : "RAIN")
        pair.failPassiveRead = false
        let retry = await pair.first.retryDraft()
        XCTAssertEqual(retry, .accepted(receipt))
        XCTAssertEqual(pair.fixture.host.deliveryCount, 1)
        XCTAssertEqual(pair.fixture.host.state.receipts.count, 1)
        pair.assertPublished(["rain"])
        await pair.close()
    }

    func testReconcilePublishesAnIndependentCommandOnce() async throws {
        let pair = try await Editors.open()
        _ = await pair.first.commit()
        pair.fixture.host.loseNextReply = true
        guard case .unresolved = await pair.fixture.commands.submit("wind") else {
            XCTFail("Expected lost reply")
            await pair.close()
            return
        }
        _ = await pair.fixture.session.reconcile()
        pair.assertPublished(["rain", "wind"])
        await pair.close()
    }

    func testRejectedCommandStillPublishesDraft() async throws {
        try await verifyRejection { await $0.fixture.commands.submit("wind") }
    }

    func testRejectedUndoStillPublishesDraft() async throws {
        try await verifyRejection { await $0.first.undo() }
    }

    func testUnchangedPassiveDisplayStillAcquiresNewBaseRevision() async throws {
        try await verifyRejection(constant: true) { await $0.fixture.commands.submit("wind") }
    }

    func testDirectCommitRefreshesOnce() async throws {
        let pair = try await Editors.open()
        let result = await pair.first.commit()
        assertAccepted(result, "Lost draft receipt")
        pair.assertPublished(["rain"])
        await pair.close()
    }

    func testTwoAcceptancesPublishBothRevisions() async throws {
        let pair = try await Editors.open()
        let result = await pair.fixture.commands.submit("wind")
        assertAccepted(result, "Lost dependent receipt")
        pair.assertPublished(["rain", "wind"])
        await pair.close()
    }

    func testPassiveReadFailureStopsDeliveryUntilRecovery() async throws {
        let pair = try await Editors.open()
        pair.failPassiveRead = true
        let result = await pair.fixture.commands.submit("wind")
        if case .unexecuted(let failure) = result {
            XCTAssertEqual(failure.stage, .admission)
        } else {
            XCTFail("Dependent request reached delivery")
        }
        await pair.recover()
        await pair.close()
    }

    func testPassiveReadFailurePreservesExplicitReceipt() async throws {
        let pair = try await Editors.open()
        pair.failPassiveRead = true
        let result = await pair.first.commit()
        assertAccepted(result, "Lost draft receipt")
        await pair.recover()
        await pair.close()
    }

    private func assertAccepted(_ result: HistorySubmissionResult, _ message: String) {
        guard case .accepted = result else {
            XCTFail("\(message). Received \(result)")
            return
        }
    }

    private func verifyRejection(
        constant: Bool = false, request: (Editors) async -> HistorySubmissionResult
    ) async throws {
        let pair = try await Editors.open(constant: constant)
        let host = pair.fixture.host
        host.fieldReadAction = { [weak host] in
            if host?.state.revision == 1 { host?.rejectNext = true }
        }
        let result = await request(pair)
        host.fieldReadAction = nil
        XCTAssertEqual(result, .rejected)
        pair.assertPublished(["rain"])

        // The passive editor must have the new opaque revision even for identical text.
        pair.window.contentView = pair.passive
        XCTAssertTrue(pair.window.makeFirstResponder(pair.passive))
        pair.passive.insertText("SNOW", replacementRange: NSRange(location: 0, length: pair.passive.string.utf16.count))
        let commit = await pair.second.commit()
        assertAccepted(commit, "Stale base revision")
        XCTAssertEqual(host.state.value, "snow")
        await pair.close()
    }
}

@MainActor private final class Editors {
    let fixture: NativeFieldTestFixture
    let active = NativeHistoryAppKitTextView()
    let passive = NativeHistoryAppKitTextView()
    let first: HistoryAttachment
    let second: HistoryAttachment
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 160), styleMask: .titled, backing: .buffered, defer: false)
    let constant: Bool
    var failPassiveRead = false
    private var refreshes: [String] = []

    private init(_ fixture: NativeFieldTestFixture, constant: Bool) throws {
        self.fixture = fixture
        self.constant = constant
        first = try fixture.session.attach(owner: active)
        second = try fixture.session.attach(owner: passive)
        window.isReleasedWhenClosed = false
    }

    static func open(constant: Bool = false) async throws -> Editors {
        _ = NSApplication.shared
        let fixture = try await NativeFieldTestFixture.open()
        let pair = try Editors(fixture, constant: constant)
        let upper = HistoryField<String>(
            id: "upper", mappingID: "upper.replace", codec: .json(), commands: fixture.commands,
            read: { [weak pair] in
                guard let pair else { throw CancellationError() }
                if pair.failPassiveRead { throw CocoaError(.fileReadNoPermission) }
                let snapshot = try pair.fixture.host.snapshot
                if pair.fixture.host.state.revision > 0 { pair.refreshes.append(snapshot.value) }
                return HistoryFieldSnapshot(
                    value: constant ? "SAME" : snapshot.value.uppercased(), revision: snapshot.revision)
            }, makeCommands: { _, value in [value.lowercased()] })
        _ = try await pair.first.bindAppKit(editors: [(pair.active, fixture.field)])
        _ = try await pair.second.bindAppKit(editors: [(pair.passive, upper)])
        pair.window.contentView = pair.active
        XCTAssertTrue(pair.window.makeFirstResponder(pair.active))
        pair.active.insertText("rain", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(pair.first.hasLiveTransaction)
        return pair
    }

    func assertPublished(_ changes: [String]) {
        XCTAssertEqual(fixture.host.state.revision, changes.count)
        XCTAssertEqual(active.string, changes.last)
        XCTAssertEqual(passive.string, constant ? "SAME" : active.string.uppercased())
        XCTAssertEqual(refreshes, changes)
        XCTAssertEqual(fixture.session.status.phase, .ready)
    }

    func recover() async {
        XCTAssertTrue(fixture.session.status.isEditingBlocked)
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        failPassiveRead = false
        _ = await fixture.session.reconcile()
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        XCTAssertTrue(fixture.session.status.canUndo)
        assertPublished(["rain"])
    }

    func close() async {
        first.disconnect()
        second.disconnect()
        window.close()
        await fixture.close()
    }
}
#endif
