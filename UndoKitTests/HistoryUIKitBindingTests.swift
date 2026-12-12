// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(UIKit)
import SwiftUI
import UIKit
import UndoKit
import XCTest

@MainActor final class HistoryUIKitBindingTests: XCTestCase {
    func testEditorAndToolbarRouteDurableHistoryOnlyWhileAvailable() async throws {
        let fixture = try await openFixture()
        let editor = NativeHistoryTextView()
        let scratch = UITextView()
        let attachment = try fixture.session.attach(owner: editor)
        let binding = try await attachment.bindUIKit(editors: [(editor, fixture.field)], localEditors: [scratch])
        let editorManager = try XCTUnwrap(editor.undoManager)
        let toolbarManager = binding.undoManager

        assertAccepted(await fixture.commands.submit("Saved"))
        XCTAssertEqual(editor.text, "Saved")
        XCTAssertTrue(editorManager.canUndo)
        XCTAssertTrue(toolbarManager.canUndo)

        attachment.isAvailable = false
        XCTAssertFalse(binding.isAvailable)
        XCTAssertEqual(binding.status.phase, .ready)
        XCTAssertFalse(binding.permitsEditing)
        XCTAssertFalse(editorManager.canUndo)
        XCTAssertTrue(toolbarManager.undoActionName.isEmpty)
        XCTAssertFalse(admitsChange(in: editor, binding: binding))
        XCTAssertTrue(admitsChange(in: scratch, binding: binding))
        assertUnexecuted(await binding.undoDocument(), cause: .busy)
        XCTAssertNil(binding.lastResult)
        toolbarManager.undo()
        await binding.waitForOperations()
        XCTAssertEqual(fixture.host.state.value, "Saved")

        attachment.isAvailable = true
        XCTAssertTrue(binding.isAvailable)
        binding.isAvailable = false
        XCTAssertFalse(toolbarManager.canUndo)
        binding.isAvailable = true
        XCTAssertTrue(toolbarManager.canUndo)
        editorManager.undo()
        await binding.waitForOperations()
        XCTAssertEqual(editor.text, "")
        XCTAssertEqual(fixture.host.state.value, "")
        XCTAssertTrue(toolbarManager.canRedo)
        toolbarManager.redo()
        await binding.waitForOperations()
        XCTAssertEqual(editor.text, "Saved")
        XCTAssertEqual(fixture.host.state.value, "Saved")
        XCTAssertEqual(fixture.host.state.revision, 3)
    }

    func testEditingEndKeepsDraftUntilAnotherBoundEditorBeginsEditing() async throws {
        let fixture = try await openFixture()
        let firstEditor = NativeHistoryTextView()
        let secondEditor = NativeHistoryTextView()
        let attachment = try fixture.session.attach(owner: firstEditor)
        let binding = try await attachment.bindUIKit(
            editors: [(firstEditor, fixture.field), (secondEditor, fixture.field)])

        XCTAssertTrue(admitsChange(in: firstEditor, binding: binding))
        firstEditor.text = "Draft"
        binding.textViewDidChange(firstEditor)
        binding.textViewDidEndEditing(firstEditor)
        await binding.waitForOperations()
        XCTAssertTrue(binding.hasLiveTransaction)
        XCTAssertEqual(fixture.host.state.value, "")
        XCTAssertFalse(admitsChange(in: secondEditor, binding: binding))

        binding.textViewDidBeginEditing(secondEditor)
        await binding.waitForOperations()
        XCTAssertFalse(binding.hasLiveTransaction)
        XCTAssertEqual(secondEditor.text, "Draft")
        XCTAssertEqual(fixture.host.state.value, "Draft")
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertNil(binding.lastResult)
    }

    func testMarkedTextDefersRequestedCommitUntilCompositionEnds() async throws {
        let fixture = try await openFixture()
        let editor = NativeHistoryTextView()
        let attachment = try fixture.session.attach(owner: editor)
        let binding = try await attachment.bindUIKit(editors: [(editor, fixture.field)])

        XCTAssertTrue(admitsChange(in: editor, binding: binding))
        editor.setMarkedText("Draft", selectedRange: NSRange(location: 5, length: 0))
        _ = try XCTUnwrap(editor.markedTextRange)
        // Report UIKit's current composition through the same callback a mounted editor uses.
        binding.textViewDidChange(editor)
        XCTAssertFalse(binding.requestCommit())
        assertUnexecuted(await binding.commit(), cause: .busy)
        assertUnexecuted(await binding.undoDocument(), cause: .busy)
        assertUnexecuted(await binding.redoDocument(), cause: .busy)
        XCTAssertNotNil(editor.markedTextRange)
        XCTAssertEqual(fixture.host.state.revision, 0)

        editor.unmarkText()
        binding.textViewDidChangeSelection(editor)
        await binding.waitForOperations()
        XCTAssertNil(editor.markedTextRange)
        XCTAssertFalse(binding.hasLiveTransaction)
        XCTAssertEqual(fixture.host.state.value, "Draft")
        XCTAssertEqual(fixture.host.state.revision, 1)
    }

    func testDisconnectRestoresOwnedDelegateAndAllowsNewEditorToRetryDraft() async throws {
        let fixture = try await openFixture()
        let editor = NativeHistoryTextView()
        let scratch = UITextView()
        let priorDelegate = TextDelegate()
        let newerDelegate = TextDelegate()
        editor.delegate = priorDelegate
        scratch.delegate = priorDelegate
        let attachment = try fixture.session.attach(owner: editor)
        let binding = try await attachment.bindUIKit(editors: [(editor, fixture.field)], localEditors: [scratch])
        let editorManager = try XCTUnwrap(editor.undoManager)
        XCTAssertIdentical(editor.delegate, binding)
        XCTAssertIdentical(scratch.delegate, binding)

        XCTAssertTrue(admitsChange(in: editor, binding: binding))
        editor.text = "Retained draft"
        binding.textViewDidChange(editor)
        scratch.delegate = newerDelegate
        binding.disconnect()
        XCTAssertIdentical(editor.delegate, priorDelegate)
        XCTAssertIdentical(scratch.delegate, newerDelegate)
        XCTAssertNotIdentical(editor.undoManager, editorManager)
        XCTAssertFalse(binding.permitsEditing)
        XCTAssertFalse(editorManager.canUndo)
        assertUnexecuted(await binding.commit(), cause: .identityConflict)
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        XCTAssertEqual(fixture.host.state.revision, 0)

        let replacement = NativeHistoryTextView()
        let nextAttachment = try fixture.session.attach(owner: replacement)
        let nextBinding = try await nextAttachment.bindUIKit(editors: [(replacement, fixture.field)])
        XCTAssertEqual(replacement.text, "Retained draft")
        XCTAssertFalse(admitsChange(in: replacement, binding: nextBinding))
        let result = await nextBinding.retryDraft()
        assertAccepted(result)
        XCTAssertEqual(nextBinding.lastResult, result)
        XCTAssertFalse(fixture.session.status.requiresDraftDecision)
        XCTAssertEqual(fixture.host.state.value, "Retained draft")
        XCTAssertEqual(fixture.host.state.revision, 1)
    }

    // Only the replacement editor may resolve the draft. The detached binding must not close its session.
    func testDiscardRestoresCommittedTextAndLeavesUndoAndRedoAvailable() async throws {
        let fixture = try await openFixture()
        let editor = NativeHistoryTextView()
        let attachment = try fixture.session.attach(owner: editor)
        let binding = try await attachment.bindUIKit(editors: [(editor, fixture.field)])
        assertAccepted(await fixture.commands.submit("Saved"))
        XCTAssertTrue(admitsChange(in: editor, binding: binding))
        editor.text = "Temporary"
        binding.textViewDidChange(editor)
        binding.disconnect()
        await binding.close()
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        XCTAssertFalse(binding.requestCommit())
        assertUnexecuted(await binding.discardDraft(), cause: .identityConflict)
        assertUnexecuted(await binding.retryDraft(), cause: .identityConflict)

        let replacement = NativeHistoryTextView()
        let current = try fixture.session.attach(owner: replacement)
        let active = try await current.bindUIKit(editors: [(replacement, fixture.field)])
        XCTAssertEqual(replacement.text, "Temporary")
        let discarded = await active.discardDraft()
        XCTAssertEqual(discarded, .noChange)
        XCTAssertEqual(replacement.text, "Saved")
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertTrue(active.permitsEditing)
        assertAccepted(await active.undoDocument())
        XCTAssertEqual(replacement.text, "")
        assertAccepted(await active.redoDocument())
        XCTAssertEqual(replacement.text, "Saved")
        XCTAssertEqual(fixture.host.state.revision, 3)
        await active.close()
        XCTAssertEqual(active.status.phase, .closed)
        XCTAssertTrue(fixture.host.closed)
    }

    private struct ActionProbe: UIViewRepresentable {
        @Environment(\.nativeHistoryUndoManager) var manager
        let report: (UndoManager?) -> Void

        func makeUIView(context: Context) -> UIView { UIView() }
        func updateUIView(_ view: UIView, context: Context) { report(manager) }
    }

    // Offscreen sizing builds the editor container and resolves the toolbar environment.
    // The installed app exercises window attachment, focus and responder delivery.
    func testSwiftUIToolbarRoutesThroughTheBoundEditorManager() async throws {
        let fixture = try await openFixture()
        let editor = NativeHistoryTextView()
        let attachment = try fixture.session.attach(owner: editor)
        let binding = try await attachment.bindUIKit(editors: [(editor, fixture.field)])
        var manager: UndoManager?
        let content = VStack {
            NativeHistorySwiftUIEditor(textView: editor)
            ActionProbe { manager = $0 }
        }.nativeHistory(binding)
        let host = UIHostingController(rootView: content)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        host.beginAppearanceTransition(true, animated: false)
        _ = host.sizeThatFits(in: host.view.bounds.size)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        host.endAppearanceTransition()
        defer {
            host.beginAppearanceTransition(false, animated: false)
            host.endAppearanceTransition()
        }
        XCTAssertNotNil(editor.superview)
        XCTAssertIdentical(manager, binding.undoManager)
        assertAccepted(await fixture.commands.submit("New"))
        XCTAssertEqual(editor.text, "New")
        try XCTUnwrap(manager).undo()
        await binding.waitForOperations()
        XCTAssertEqual(editor.text, "")
        XCTAssertEqual(fixture.host.state.revision, 2)
    }

    func testCachedSwiftUIEditorAndBodyDoNotRetainUIKitEditor() {
        weak var nativeEditor: UITextView?
        let cached = autoreleasepool {
            let editor = NativeHistoryTextView()
            nativeEditor = editor
            let view = NativeHistorySwiftUIEditor(textView: editor)
            return (view, view.body)
        }

        withExtendedLifetime(cached) { XCTAssertNil(nativeEditor) }
    }

    private func openFixture() async throws -> NativeFieldTestFixture {
        let fixture = try await NativeFieldTestFixture.open()
        addTeardownBlock { await fixture.close() }
        return fixture
    }

    private func admitsChange(in editor: UITextView, binding: NativeHistoryUIKitBinding) -> Bool {
        binding.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "Draft")
    }

    private func assertUnexecuted(
        _ result: HistorySubmissionResult, cause: HistoryFailureCause,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .unexecuted(let failure) = result else {
            XCTFail("Expected unexecuted, got \(result)", file: file, line: line)
            return
        }
        XCTAssertEqual(failure.cause, cause, file: file, line: line)
    }

    private final class TextDelegate: NSObject, UITextViewDelegate {}
}
#endif
