// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryHostRefreshTests: XCTestCase {
    func testExplicitCommitRendersTheAcceptedValueOnce() async throws {
        let editor = try await HostField.open()
        XCTAssertTrue(editor.change())
        let commit = await editor.attachment.commit()
        guard case .accepted = commit else {
            XCTFail("Expected an accepted draft")
            return
        }
        XCTAssertEqual(editor.rendered, ["rain"])
        await editor.close()
    }

    func testFollowerSharingTheDraftDoesNotRepublishIt() async throws {
        let admitted = XCTestExpectation(description: "Follower reserved before draft completion")
        let editor = try await HostField.open { value in
            if value == "wind" { admitted.fulfill() }
            return value
        }
        XCTAssertTrue(editor.change())
        let host = editor.fixture.host
        let paused = host.pauseDelivery()
        let commit = ObservedHistoryTask("Commit") { await editor.attachment.commit() }
        defer { host.resume(); commit.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else { return }
        let follower = ObservedHistoryTask("Follower") { await editor.fixture.commands.submit("wind") }
        defer { follower.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else { return }
        host.resume()
        guard case .accepted = await commit.result(), case .accepted = await follower.result() else {
            XCTFail("Both distinct changes should succeed")
            return
        }
        XCTAssertEqual(editor.rendered, ["rain", "wind"])
        XCTAssertEqual(host.state.receipts.count, 2)
        await editor.close()
    }

    func testCancelledDependentDoesNotHideOrRepeatTheAcceptedDraft() async throws {
        let editor = try await HostField.open()
        XCTAssertTrue(editor.change())
        let host = editor.fixture.host
        let paused = host.pauseDelivery()
        let dependent = ObservedHistoryTask("Dependent") { await editor.fixture.commands.submit("wind") }
        defer { host.resume(); dependent.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else { return }
        dependent.task.cancel()
        guard case .unexecuted = await dependent.result() else {
            XCTFail("Cancelled request was delivered")
            return
        }
        host.resume()
        await waitForHistoryTestState("accepted draft to finish") { editor.fixture.session.status.phase == .ready }
        XCTAssertEqual(editor.rendered, ["rain"])
        XCTAssertEqual(host.state.receipts.count, 1)
        await editor.close()
    }

    func testReconciliationPublishesRecoveredAcceptanceOnce() async throws {
        let editor = try await HostField.open()
        editor.fixture.host.loseNextReply = true
        let result = await editor.fixture.commands.submit("wind")
        guard case .unresolved = result else {
            XCTFail("Expected a lost reply")
            return
        }
        XCTAssertTrue(editor.rendered.isEmpty)
        let recovered = await editor.fixture.session.reconcile()
        guard case .accepted = recovered else {
            XCTFail("Expected the original receipt")
            return
        }
        XCTAssertEqual(editor.rendered, ["wind"])
        XCTAssertEqual(editor.fixture.host.state.receipts.count, 1)
        await editor.close()
    }

    func testAcceptedDraftThenCommandRendersBothInOrder() async throws {
        let editor = try await HostField.open()
        XCTAssertTrue(editor.change())
        let result = await editor.fixture.commands.submit("wind")
        guard case .accepted = result else {
            XCTFail("Expected a successful dependent Command")
            return
        }
        XCTAssertEqual(editor.rendered, ["rain", "wind"])
        await editor.close()
    }
}

@MainActor private final class HostField {
    let fixture: NativeFieldTestFixture
    let attachment: HistoryAttachment
    var rendered: [String] = []
    private var value = ""
    private var binding: HistoryFieldBinding<String>?

    private init(_ fixture: NativeFieldTestFixture) throws {
        self.fixture = fixture
        attachment = try fixture.session.attach(owner: NSObject())
    }

    static func open(capture: @escaping @Sendable (String) -> String = { $0 }) async throws -> HostField {
        let fixture = try await NativeFieldTestFixture.open(capture: capture)
        let editor = try HostField(fixture)
        editor.binding = try await editor.attachment.bindField(
            fixture.field, liveUndoManager: UndoManager(),
            capture: { [weak editor] in (editor?.value ?? "", false) },
            render: { [weak editor] value in
                editor?.value = value
                editor?.rendered.append(value)
            }, retireLiveEdits: {})
        XCTAssertEqual(editor.rendered, [""])
        editor.rendered.removeAll()
        return editor
    }

    func change() -> Bool { binding?.performEdit { value = "rain" } == true }

    func close() async {
        attachment.disconnect()
        await fixture.close()
    }
}
