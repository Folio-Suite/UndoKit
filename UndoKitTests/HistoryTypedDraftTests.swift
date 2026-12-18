// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import XCTest

@testable import UndoKit

@MainActor final class HistoryTypedDraftTests: XCTestCase {
    func testFormattingAloneSettlesOnceAndSurvivesUndoAndRedo() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, editor) = try await fixture.richEditor()
        let bold = DraftParagraph(bold: true)
        XCTAssertEqual(editor.value.text, bold.text)
        try editor.change(bold)
        guard case .accepted = await attachment.commit() else { return XCTFail("Formatting was lost") }
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        XCTAssertTrue(editor.value.bold)
        _ = await attachment.undo()
        XCTAssertFalse(editor.value.bold)
        _ = await attachment.redo()
        XCTAssertEqual(editor.value, bold)
        attachment.disconnect()
        await fixture.close()
    }

    func testAcceptedDraftReopensWithoutApplyingTheCommandTwice() async throws {
        let first = try await NativeFieldTestFixture.open()
        let (original, editor) = try await first.richEditor()
        try editor.change(.init(bold: true))
        first.host.loseNextReply = true
        guard case .unresolved = await original.commit() else { return XCTFail("Expected an interrupted reply") }
        let receipts = first.host.state.receipts.keys.sorted()
        XCTAssertEqual(receipts.count, 1)
        await first.session.close()
        original.disconnect()

        let second = try await first.reopen()
        let (attachment, recovered) = try await second.richEditor()
        XCTAssertEqual(recovered.value, DraftParagraph(bold: true))
        XCTAssertTrue(attachment.status.requiresDraftDecision)
        guard case .accepted = await attachment.retryDraft() else { return XCTFail("Retry failed") }
        XCTAssertEqual(second.host.state.receipts.keys.sorted(), receipts)
        XCTAssertEqual(second.host.state.revision, 1)
        XCTAssertFalse(attachment.status.requiresDraftDecision)
        attachment.disconnect()
        await second.close()
    }

    func testReopenedProposalSurvivesConflictingBindingAndRequiresAnExplicitDecision() async throws {
        let first = try await NativeFieldTestFixture.open()
        let (original, editor) = try await first.richEditor()
        try editor.change(.init(bold: true))
        let conflict = HistoryField<String>(
            id: "paragraph", mappingID: "weight.v1", codec: .json(), commands: first.commands,
            read: { try first.host.snapshot }, makeCommands: { _, value in [value] })
        do {
            _ = try await first.session.nativeCoordinator.register(conflict)
            XCTFail("A different value type replaced a bound draft")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        await first.session.close()
        original.disconnect()
        let second = try await first.reopen()
        let (restored, recovered) = try await second.richEditor()
        XCTAssertTrue(restored.status.requiresDraftDecision)
        XCTAssertEqual(recovered.value, DraftParagraph(bold: true))
        let discarded = await restored.discardDraft()
        XCTAssertEqual(discarded, .noChange)
        XCTAssertEqual(recovered.value, DraftParagraph())
        XCTAssertTrue(second.host.state.receipts.isEmpty)
        restored.disconnect()
        await second.close()
    }

    func testMatchingRichBaseStillRequiresItsRevision() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, editor) = try await fixture.richEditor()
        try editor.change(.init(bold: true))
        fixture.host.state.revision += 1
        guard case .unexecuted(let failure) = await attachment.commit() else {
            return XCTFail("Committed across an external revision")
        }
        XCTAssertEqual(failure.cause, .identityConflict)
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        _ = await attachment.discardDraft()
        attachment.disconnect()
        await fixture.close()
    }

    func testOverLimitValueBlocksDependentWorkUntilExplicitDiscard() async throws {
        let fixture = try await NativeFieldTestFixture.open(limits: HistoryLimits(maxPayloadBytes: 1_024))
        let (attachment, editor) = try await fixture.richEditor()
        try editor.change(.init(bold: true))
        try editor.change(.init(text: String(repeating: "x", count: 1_025)))
        XCTAssertEqual(attachment.status.issue?.cause, .capacity)
        guard case .unexecuted = await fixture.commands.submit("later") else {
            return XCTFail("Bypassed a blocked draft")
        }
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        let result = await attachment.discardDraft()
        XCTAssertEqual(result, .noChange)
        XCTAssertEqual(editor.value, DraftParagraph())
        attachment.disconnect()
        await fixture.close()
    }
}

private struct DraftParagraph: Codable, Equatable {
    var text = "Rain"
    var bold = false
}

extension NativeFieldTestFixture {
    fileprivate func richEditor() async throws -> (HistoryAttachment, TestFieldEditor<DraftParagraph>) {
        let field = HistoryField<DraftParagraph>(
            id: "paragraph", mappingID: "weight.v1", codec: .json(), commands: commands,
            read: {
                let current = try self.host.snapshot
                return .init(value: DraftParagraph(bold: current.value == "bold"), revision: current.revision)
            }, makeCommands: { base, proposal in
                base.value == proposal ? [] : [proposal.bold ? "bold" : "regular"]
            })
        let attachment = try session.attach(owner: NSObject())
        let editor = TestFieldEditor(attachment: attachment, field: field.id, initial: DraftParagraph())
        editor.value = try await session.nativeCoordinator.register(field)
        attachment.platform = editor
        session.nativeCoordinator.register(editor)
        session.nativeCoordinator.restoreTransaction(attachment: attachment.id, control: editor.control, field: field.id)
        return (attachment, editor)
    }
}
