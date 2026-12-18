// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryHostEditorTests: XCTestCase {
    func testTwoWindowsShareAFieldAndOnlyTheOwnerMayEditBeforeCommit() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let first = try await ParagraphEditor(fixture)
        let other = try await ParagraphEditor(fixture)
        XCTAssertTrue(first.change(1))
        XCTAssertTrue(first.attachment.hasLiveTransaction)
        XCTAssertFalse(other.change(2))
        XCTAssertEqual(other.weight, 0)
        XCTAssertThrowsError(try fixture.session.advanced.withSynchronousCoordinatedCopy(
            to: fixture.root.appendingPathComponent("copy.sqlite")
        ) { _ in XCTFail("Save published live work") })
        guard case .accepted = await other.attachment.commit() else {
            XCTFail("Settlement failed")
            return
        }
        XCTAssertEqual(other.weight, 1)
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        XCTAssertEqual(first.retirements, 1)
        XCTAssertEqual(other.retirements, 0)
        await fixture.close()
    }

    func testTypedCommandWaitsForCompositionAndRefusalProtectsOlderHistory() async throws {
        let admitted = XCTestExpectation(description: "Ordered behind composition")
        let fixture = try await NativeFieldTestFixture.open(capture: { value in
            if value == "3" { admitted.fulfill() }
            return value
        })
        let first = try await ParagraphEditor(fixture)
        let other = try await ParagraphEditor(fixture)
        XCTAssertTrue(first.change(1, composing: true))
        let command = ObservedHistoryTask("Complete the pending command") {
            await fixture.commands.submit("3")
        }
        defer { command.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else {
            await fixture.close()
            return
        }
        XCTAssertFalse(other.change(8))
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        XCTAssertTrue(first.change(2))
        guard case .accepted = await command.result() else {
            XCTFail("Follower failed")
            return
        }
        XCTAssertEqual(other.weight, 3)
        XCTAssertEqual(fixture.host.state.revision, 2)
        XCTAssertTrue(first.change(4))
        fixture.host.rejectNext = true
        guard case .unexecuted(let failure) = await other.attachment.undo() else {
            XCTFail("Undo crossed a refused draft")
            return
        }
        XCTAssertEqual(failure.cause, .prerequisiteRejected)
        XCTAssertEqual(other.weight, 3)
        XCTAssertEqual(fixture.host.state.revision, 2)
        _ = await first.attachment.discardDraft()
        XCTAssertEqual(first.weight, 3)
        await fixture.close()
    }

    func testBaselineKeepsLiveRedoAndOnlyOwnedActionsRetire() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let editor = try await ParagraphEditor(fixture)
        XCTAssertTrue(editor.change(1))
        XCTAssertTrue(editor.binding.performEdit { editor.live.undo() })
        XCTAssertEqual(editor.weight, 0)
        XCTAssertTrue(editor.live.canRedo)
        XCTAssertTrue(editor.attachment.hasLiveTransaction)
        XCTAssertTrue(editor.binding.performEdit { editor.live.redo() })
        XCTAssertEqual(editor.weight, 1)
        guard case .accepted = await editor.attachment.commit() else {
            XCTFail("No durable group")
            return
        }
        XCTAssertFalse(editor.live.canUndo)
        XCTAssertEqual(editor.retirements, 1)
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        await fixture.close()
    }

    func testUnrelatedCallbackTargetingEditorSurvivesDetachUntilCertified() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let editor = try await ParagraphEditor(fixture)
        let other = try await ParagraphEditor(fixture)
        XCTAssertTrue(editor.change(7))
        weak var witness: NSObject?
        do {
            let marker = NSObject()
            witness = marker
            editor.attachment.undoManager.registerUndo(withTarget: editor) { [marker] _ in
                XCTFail("Unknown callback invoked: \(marker)")
            }
        }
        XCTAssertEqual(other.attachment.status.issue?.cause, .hostProtocol)
        XCTAssertFalse(editor.change(9))
        editor.attachment.disconnect()
        XCTAssertNotNil(witness)
        XCTAssertEqual(editor.retirements, 1)
        XCTAssertFalse(editor.change(10))
        try await other.attachment.reconcileNativeRegistrations()
        XCTAssertNil(witness)
        _ = await other.attachment.discardDraft()
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        await fixture.close()
    }

    func testDetachedDraftReopensOnThePublicBindingAndRetriesOnlyOnce() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let editor = try await ParagraphEditor(fixture)
        editor.attachment.isAvailable = false
        XCTAssertFalse(editor.change(2))
        editor.attachment.isAvailable = true
        XCTAssertTrue(editor.change(1))
        editor.attachment.disconnect()
        XCTAssertFalse(editor.change(2))
        await fixture.session.close()
        let second = try await fixture.reopen()
        let recovered = try await ParagraphEditor(second)
        XCTAssertTrue(recovered.attachment.status.requiresDraftDecision)
        XCTAssertEqual(recovered.weight, 1)
        XCTAssertFalse(recovered.change(3))
        guard case .accepted = await recovered.attachment.retryDraft() else {
            XCTFail("Retry failed")
            return
        }
        XCTAssertEqual(second.host.state.receipts.count, 1)
        XCTAssertEqual(recovered.weight, 1)
        await second.close()
    }
}

@MainActor final class HistoryHostEditorAdmissionTests: XCTestCase {
    func testRefusesDocumentManagerAndDuplicateOrUnavailableBindings() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let attachment = try fixture.session.attach(owner: NSObject())
        func attempt(_ stack: UndoManager) async throws -> HistoryFieldBinding<String> {
            try await attachment.bindField(
                fixture.field, liveUndoManager: stack, capture: { ("", false) },
                render: { _ in }, retireLiveEdits: {})
        }
        do {
            _ = try await attempt(attachment.undoManager)
            XCTFail("The document facade cannot represent owned live inverses")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .invalidInput) }
        attachment.isAvailable = false
        do {
            _ = try await attempt(UndoManager())
            XCTFail("Unavailable presentation bound")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .busy) }
        attachment.isAvailable = true
        let original = try await attempt(UndoManager())
        do {
            _ = try await attempt(UndoManager())
            XCTFail("Occupied presentation rebound")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .busy) }
        attachment.disconnect()
        XCTAssertFalse(original.performEdit { XCTFail("Retired binding mutated") })
        await fixture.close()
    }

    func testSynchronousBindingRequiresAdmissionBeforeMutating() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let editor = try await ParagraphEditor(fixture)
        let other = try await ParagraphEditor(fixture)
        let ran = editor.binding.performEdit {
            XCTAssertTrue(editor.attachment.hasLiveTransaction)
            XCTAssertFalse(editor.change(2))
            XCTAssertFalse(other.change(2))
            editor.weight = 1
        }
        XCTAssertTrue(ran)
        _ = await editor.attachment.commit()
        XCTAssertEqual(other.weight, 1)
        await fixture.close()
    }

    func testDetachingWhileAnotherWindowWaitsForCompositionCancelsTheFollower() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        _ = await fixture.commands.submit("5")
        let editor = try await ParagraphEditor(fixture)
        let other = try await ParagraphEditor(fixture)
        XCTAssertTrue(editor.change(1, composing: true))
        let waiting = ObservedHistoryTask("Undo must finish after the composing window closes") {
            await other.attachment.undo()
        }
        await waitForHistoryTestState("Document Undo waiting for marked text") {
            other.attachment.status.phase == .busy
        }
        // Allow the Undo invocation to reach the input-method wait after reserving its turn.
        for _ in 0..<10 { await Task.yield() }
        editor.attachment.disconnect()
        guard case .unexecuted = await waiting.result() else {
            XCTFail("Undo did not stop after the editor disconnected")
            await fixture.session.close()
            return
        }
        XCTAssertTrue(other.attachment.status.requiresDraftDecision)
        XCTAssertEqual(fixture.host.state.value, "5")
        let recovered = try await ParagraphEditor(fixture)
        XCTAssertEqual(recovered.weight, 1)
        guard case .accepted = await recovered.attachment.retryDraft() else {
            XCTFail("The captured draft could not be retried")
            return
        }
        XCTAssertEqual(fixture.host.state.revision, 2)
        await fixture.close()
    }

    func testDisconnectDuringRegistrationCannotGrantDiscardAuthority() async throws {
        let first = try await NativeFieldTestFixture.open()
        let editor = try await ParagraphEditor(first)
        XCTAssertTrue(editor.change(1))
        await first.session.close()
        let next = try await first.reopen()
        let journal = try next.journalURL(fieldID: "paragraph")
        let saved = try Data(contentsOf: journal)
        let presentation = try next.session.attach(owner: NSObject())
        let field = HistoryField<Int>(
            id: "paragraph", mappingID: "weight", codec: .json(), commands: next.commands,
            read: { .init(value: 0, revision: Data("0".utf8)) }, makeCommands: { _, value in [String(value)] })
        let center = NotificationCenter.default
        let observer = center.addObserver(
            forName: .NSUndoManagerCheckpoint, object: presentation.undoManager, queue: nil
        ) { _ in MainActor.assumeIsolated { presentation.disconnect() } }
        defer { center.removeObserver(observer) }
        do {
            _ = try await presentation.bindField(
                field, liveUndoManager: UndoManager(), capture: { (0, false) },
                render: { _ in }, retireLiveEdits: {})
            XCTFail("The editor disconnected during installation")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        let other = try next.session.attach(owner: NSObject())
        guard case .unexecuted = await other.discardDraft() else {
            await next.close()
            XCTFail("Failed binding allowed removal")
            return
        }
        await next.session.close()
        XCTAssertEqual(try Data(contentsOf: journal), saved)
        let fresh = try await next.reopen()
        let restored = try await ParagraphEditor(fresh)
        XCTAssertEqual(restored.weight, 1)
        _ = await restored.attachment.discardDraft()
        await fresh.close()
    }

    func testOversizedCaptureKeepsThePriorJournalAndBlocksUndo() async throws {
        let fixture = try await NativeFieldTestFixture.open(limits: HistoryLimits(maxPayloadBytes: 1_024))
        let editor = try fixture.session.attach(owner: NSObject())
        let other = try fixture.session.attach(owner: NSObject())
        let draft = NSMutableString(string: "")
        let binding = try await editor.bindField(
            fixture.field, liveUndoManager: UndoManager(),
            capture: { (draft as String, false) }, render: { draft.setString($0) }, retireLiveEdits: {})
        XCTAssertTrue(binding.performEdit { draft.setString("last good edit") })
        let journal = try fixture.journalURL()
        let prior = try Data(contentsOf: journal)
        XCTAssertTrue(binding.performEdit { draft.setString(String(repeating: "x", count: 1_025)) })
        XCTAssertEqual(other.status.issue?.cause, .capacity)
        guard case .unexecuted = await other.undo() else {
            XCTFail("Undo bypassed the draft")
            return
        }
        XCTAssertEqual(try Data(contentsOf: journal), prior)
        _ = await other.discardDraft()
        await fixture.close()
    }
}

@MainActor private final class ParagraphEditor {
    let attachment: HistoryAttachment
    private final class State {
        var weight = 0
        var composing = false
        var retirements = 0
    }
    private let state = State()
    let live = UndoManager()
    var weight: Int {
        get { state.weight }
        set { state.weight = newValue }
    }
    var retirements: Int { state.retirements }
    let binding: HistoryFieldBinding<Int>

    init(_ fixture: NativeFieldTestFixture) async throws {
        let field = HistoryField<Int>(
            id: "paragraph", mappingID: "weight", codec: .json(), commands: fixture.commands,
            read: {
                let snapshot = try fixture.host.snapshot
                return .init(value: Int(snapshot.value) ?? 0, revision: snapshot.revision)
            }, makeCommands: { base, value in base.value == value ? [] : [String(value)] })
        attachment = try fixture.session.attach(owner: NSObject())
        live.groupsByEvent = false
        let state = self.state
        let live = self.live
        binding = try await attachment.bindField(
            field, liveUndoManager: live,
            capture: { (state.weight, state.composing) },
            render: { state.weight = $0 },
            retireLiveEdits: {
                state.retirements += 1
                live.removeAllActions()
            })
    }

    func change(_ value: Int, composing: Bool = false) -> Bool {
        binding.performEdit {
            state.composing = composing
            live.beginUndoGrouping()
            apply(value)
            live.endUndoGrouping()
        }
    }

    private func apply(_ value: Int) {
        let previous = weight
        live.registerUndo(withTarget: self) { editor in editor.apply(previous) }
        weight = value
    }
}
