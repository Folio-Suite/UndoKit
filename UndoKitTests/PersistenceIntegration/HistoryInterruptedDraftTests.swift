// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import CoreData
import Darwin
import Foundation
import XCTest

@testable import UndoKit

@MainActor final class HistoryInterruptedDraftTests: XCTestCase {
    private let process = HistoryTestProcess(
        testClass: HistoryInterruptedDraftTests.self,
        selector: "UndoKitTests.HistoryInterruptedDraftTests/testInterruptedDraftDecisions")

    func testInterruptedDraftDecisions() async throws {
        if try await process.runRequestedPhase({ _, root in
            let fixture = try await open(root, mode: .create)
            let (attachment, adapter) = try await fixture.adapter()
            try adapter.change("retained draft")
            // The next synchronous save persists preparation. Exit before delivery can start.
            let center = NotificationCenter.default
            let observer = center.addObserver(
                forName: .NSManagedObjectContextDidSave, object: nil, queue: nil
            ) { _ in _exit(91) }
            defer { center.removeObserver(observer) }
            _ = await attachment.commit()
            XCTFail("Writer survived the preparation save")
        }) { return }

        for decision in Decision.allCases { try await verify(decision) }
        try await verifyConflictingIntent()
    }

    private func open(_ root: URL, mode: HistoryOpenMode) async throws -> NativeFieldTestFixture {
        let host = NativeFieldTestHost(
            directory: root, scope: Migration020Fixture.mainScope, working: Migration020Fixture.working)
        return try await NativeFieldTestFixture.open(host: host, mode: mode)
    }

    private enum Decision: CaseIterable { case discard, retry, retryAfterRevisionChange, retryAfterValueChange }

    private func interruptedDraft(in root: URL) async throws -> NativeFieldTestFixture {
        try await process.run("prepare", root: root, expected: 91)
        let fixture = try await open(root, mode: .existing)
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        XCTAssertEqual(fixture.host.state.revision, 0)
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        return fixture
    }

    private func verify(_ decision: Decision) async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let reopened = try await interruptedDraft(in: root)
        let (attachment, adapter) = try await reopened.adapter()
        XCTAssertEqual(adapter.value, "retained draft")
        XCTAssertTrue(reopened.session.status.requiresDraftDecision)
        guard case .unexecuted = await reopened.commands.submit("too soon") else {
            XCTFail("Ordinary work bypassed a draft decision")
            return
        }
        let journal = try reopened.journalURL()
        let bytes = try Data(contentsOf: journal)
        let original = try XCTUnwrap(JSONDecoder().decode(HistoryFieldJournal.self, from: bytes).prepared)
        switch decision {
        case .discard:
            let result = await attachment.discardDraft()
            XCTAssertEqual(result, .noChange)
            XCTAssertEqual(adapter.value, "")
            XCTAssertEqual(reopened.host.state.revision, 0)
            XCTAssertTrue(reopened.host.state.receipts.isEmpty)
        case .retry:
            let result = await attachment.retryDraft()
            guard case .accepted(let receipt) = result else {
                XCTFail("Retry failed \(result)")
                return
            }
            XCTAssertNotEqual(receipt.token.command, original.id)
            XCTAssertEqual(reopened.host.state.value, "retained draft")
            XCTAssertEqual(reopened.host.state.revision, 1)
            XCTAssertEqual(reopened.host.state.receipts.count, 1)
        case .retryAfterRevisionChange, .retryAfterValueChange:
            if decision == .retryAfterRevisionChange {
                reopened.host.state.revision += 1
            } else {
                reopened.host.state.value = "changed elsewhere"
            }
            _ = await attachment.retryDraft()
            XCTAssertEqual(reopened.session.status.issue?.cause, .identityConflict)
            XCTAssertTrue(reopened.session.status.requiresDraftDecision)
            XCTAssertTrue(reopened.host.state.receipts.isEmpty)
            XCTAssertEqual(adapter.value, "retained draft")
            XCTAssertEqual(try Data(contentsOf: journal), bytes)
            let result = await attachment.discardDraft()
            XCTAssertEqual(result, .noChange)
            XCTAssertEqual(adapter.value, reopened.host.state.value)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        try await verifyEditingResumed(reopened, attachment)
    }

    private func verifyConflictingIntent() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await interruptedDraft(in: root)
        let journal = try fixture.journalURL()
        let bytes = try Data(contentsOf: journal)
        var entry = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var command = try XCTUnwrap(entry["prepared"] as? [String: Any])
        command["fingerprint"] = Data("different intent".utf8).base64EncodedString()
        entry["prepared"] = command
        try JSONSerialization.data(withJSONObject: entry, options: .sortedKeys).write(to: journal)
        let (bound, adapter) = try await fixture.adapter()
        guard case .unexecuted = await bound.discardDraft() else {
            XCTFail("A matching identifier alone allowed discard")
            return
        }
        _ = await bound.retryDraft()
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        XCTAssertEqual(adapter.value, "retained draft")
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        bound.disconnect()
        await fixture.session.close()
        let retained = try JSONDecoder().decode(HistoryFieldJournal.self, from: Data(contentsOf: journal))
        XCTAssertEqual(retained.prepared?.fingerprint, Data("different intent".utf8))
    }

    private func verifyEditingResumed(_ fixture: NativeFieldTestFixture, _ attachment: HistoryAttachment) async throws {
        XCTAssertFalse(fixture.session.status.requiresDraftDecision)
        guard case .accepted = await fixture.commands.submit("after decision") else {
            XCTFail("Decision left editing blocked")
            return
        }
        await fixture.session.close()
        attachment.disconnect()
        let reopened = try await fixture.reopen()
        let (bound, adapter) = try await reopened.adapter()
        XCTAssertEqual(adapter.value, "after decision")
        XCTAssertFalse(reopened.session.status.requiresDraftDecision)
        guard case .accepted = await reopened.commands.submit("after reopen") else {
            XCTFail("Reopening blocked editing again")
            return
        }
        bound.disconnect()
        await reopened.session.close()
    }
}
#endif
