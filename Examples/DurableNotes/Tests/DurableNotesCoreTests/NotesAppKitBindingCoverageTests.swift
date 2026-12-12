// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import DurableNotesCore
import SwiftUI
import UndoKit
import XCTest

extension NotesAppKitBindingTests {
    private struct ActionProbe: NSViewRepresentable {
        @Environment(\.nativeHistoryUndoManager) var manager
        let report: (UndoManager?) -> Void

        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { report(manager) }
    }

    func testSwiftUIToolbarUsesTheDocumentBindingForUndo() async throws {
        try await withBoundEditors { editors in
            var manager: UndoManager?
            let toolbar = NSHostingView(rootView: ActionProbe { manager = $0 }.nativeHistory(editors.binding))
            toolbar.frame = NSRect(x: 0, y: 0, width: 80, height: 20)
            try XCTUnwrap(editors.window.contentView).addSubview(toolbar)
            toolbar.layoutSubtreeIfNeeded()
            XCTAssertIdentical(manager, editors.binding.undoManager)
            editors.focus(editors.body)
            _ = await editors.lease.edit(title: "", body: "Saved", in: editors.session)
            XCTAssertEqual(editors.body.string, "Saved")
            try XCTUnwrap(manager).undo()
            await editors.binding.waitForOperations()
            XCTAssertEqual(editors.body.string, "")
        }
    }

    func testFocusedScratchUndoAndRedoStayLocalBesideDurableHistory() async throws {
        try await withBoundEditors { editors in
            _ = await editors.lease.edit(title: "", body: "Saved", in: editors.session)
            let menuUndo = NSMenuItem(
                title: "Undo", action: #selector(NativeHistoryAppKitTextView.undo(_:)), keyEquivalent: "")
            let menuRedo = NSMenuItem(
                title: "Redo", action: #selector(NativeHistoryAppKitTextView.redo(_:)), keyEquivalent: "")
            let documentManager = editors.attachment.undoManager
            editors.focus(editors.body)
            XCTAssertTrue(documentManager.canUndo)

            editors.focus(editors.scratch)
            XCTAssertFalse(documentManager.canUndo)
            XCTAssertFalse(editors.scratch.validateUserInterfaceItem(menuUndo))
            documentManager.undo()

            try editors.insert("Scratch", in: editors.scratch)
            XCTAssertTrue(documentManager.canUndo)
            XCTAssertTrue(editors.scratch.validateUserInterfaceItem(menuUndo))
            editors.scratch.undo(nil)
            XCTAssertEqual(editors.scratch.string, "")
            XCTAssertTrue(documentManager.canRedo)
            XCTAssertTrue(editors.scratch.validateUserInterfaceItem(menuRedo))
            editors.scratch.redo(nil)
            XCTAssertEqual(editors.scratch.string, "Scratch")

            editors.focus(editors.body)
            editors.body.undo(nil)
            await editors.binding.waitForOperations()
            XCTAssertEqual(editors.body.string, "")
            XCTAssertTrue(editors.body.validateUserInterfaceItem(menuRedo))
            editors.body.redo(nil)
            await editors.binding.waitForOperations()
            let note = try await editors.lease.read()
            XCTAssertEqual(note.note.body, "Saved")
            XCTAssertEqual(note.applicationCount, 3)
            XCTAssertEqual(editors.scratch.string, "Scratch")
        }
    }

    func testNativeMarkedTextDefersCommitUntilCompositionFinishes() async throws {
        try await withBoundEditors { editors in
            let body = editors.body
            editors.focus(body)
            try editors.insert("Draft ", in: body)
            let manager = try XCTUnwrap(body.undoManager)
            manager.beginUndoGrouping()
            body.setMarkedText(
                "ka", selectedRange: NSRange(location: 2, length: 0), replacementRange: body.selectedRange())
            manager.endUndoGrouping()
            XCTAssertTrue(body.hasMarkedText())
            XCTAssertEqual(body.string, "Draft ka")
            XCTAssertFalse(manager.canUndo)
            XCTAssertFalse(manager.canRedo)
            let result = await editors.binding.commit()
            guard case .unexecuted(let failure) = result else { return XCTFail("Commit during composition: \(result)") }
            XCTAssertEqual(failure.cause, .busy)
            XCTAssertFalse(editors.binding.requestCommit())
            let composing = try await editors.lease.read()
            XCTAssertEqual(composing.note.body, "")
            XCTAssertEqual(composing.applicationCount, 0)

            manager.beginUndoGrouping()
            body.insertText("か", replacementRange: body.markedRange())
            manager.endUndoGrouping()
            XCTAssertFalse(body.hasMarkedText())
            await editors.binding.waitForOperations()
            let committed = try await editors.lease.read()
            XCTAssertEqual(committed.note.body, "Draft か")
            XCTAssertEqual(committed.applicationCount, 1)
            XCTAssertFalse(editors.binding.hasLiveTransaction)
        }
    }

    func testFocusTransferAndEditingEndSettleSeparateDurableUndoGroups() async throws {
        try await withBoundEditors { editors in
            editors.focus(editors.body)
            try editors.insert("Body", in: editors.body)
            let draft = try await editors.lease.read()
            XCTAssertEqual(draft.applicationCount, 0)
            editors.focus(editors.title)
            await editors.binding.waitForOperations()
            let bodyAccepted = try await editors.lease.read()
            XCTAssertEqual(bodyAccepted.note, Note(body: "Body"))
            XCTAssertEqual(bodyAccepted.applicationCount, 1)

            try editors.insert("Title", in: editors.title)
            XCTAssertTrue(editors.window.makeFirstResponder(nil))
            await editors.binding.waitForOperations()
            let titleAccepted = try await editors.lease.read()
            XCTAssertEqual(titleAccepted.note, Note(title: "Title", body: "Body"))
            XCTAssertEqual(titleAccepted.applicationCount, 2)

            let undone = await editors.binding.undoDocument()
            guard case .accepted = undone else { return XCTFail("Undo the title group: \(undone)") }
            XCTAssertEqual(editors.title.string, "")
            XCTAssertEqual(editors.body.string, "Body")
            let redone = await editors.binding.redoDocument()
            guard case .accepted = redone else { return XCTFail("Redo the title group: \(redone)") }
            XCTAssertEqual(editors.title.string, "Title")
            XCTAssertEqual(editors.body.string, "Body")
        }
    }

    func testUnavailableEditorPreservesItsDraftAndResumesNativeUndo() async throws {
        try await withBoundEditors { editors in
            let binding = editors.binding
            let body = editors.body
            editors.focus(body)
            try editors.insert("Draft", in: body)
            let manager = try XCTUnwrap(body.undoManager)
            XCTAssertTrue(binding.isAvailable)
            XCTAssertTrue(manager.canUndo)

            binding.isAvailable = false
            XCTAssertFalse(binding.isAvailable)
            XCTAssertFalse(binding.permitsEditing)
            XCTAssertFalse(manager.canUndo)
            XCTAssertFalse(manager.canRedo)
            body.undo(nil)
            XCTAssertFalse(body.shouldChangeText(in: body.selectedRange(), replacementString: " blocked"))
            assertUnexecuted(await binding.commit(), cause: .busy)
            assertUnexecuted(await binding.undoDocument(), cause: .busy)
            assertUnexecuted(await binding.redoDocument(), cause: .busy)
            XCTAssertFalse(binding.requestCommit())
            XCTAssertEqual(body.string, "Draft")
            let saved = try await editors.lease.read()
            XCTAssertEqual(saved.applicationCount, 0)

            binding.isAvailable = true
            XCTAssertTrue(binding.permitsEditing)
            XCTAssertTrue(manager.canUndo)
            body.undo(nil)
            XCTAssertEqual(body.string, "")
            XCTAssertTrue(manager.canRedo)
            body.redo(nil)
            XCTAssertEqual(body.string, "Draft")
        }
    }

    func testDisconnectRetiresNativeUndoAndReplacementCanDiscardRetainedDraft() async throws {
        try await withBoundEditors { editors in
            let binding = editors.binding
            _ = await editors.lease.edit(title: "", body: "Saved", in: editors.session)
            editors.focus(editors.body)
            editors.body.setSelectedRange(NSRange(location: 5, length: 0))
            try editors.insert(" draft", in: editors.body)
            let previousManager = try XCTUnwrap(editors.body.undoManager)
            XCTAssertTrue(previousManager.canUndo)

            binding.disconnect()
            XCTAssertFalse(binding.hasLiveTransaction)
            XCTAssertFalse(binding.permitsEditing)
            XCTAssertFalse(previousManager.canUndo)
            XCTAssertFalse(previousManager.canRedo)
            XCTAssertNotIdentical(editors.body.undoManager, previousManager)
            XCTAssertFalse(binding.requestCommit())
            assertUnexecuted(await binding.commit(), cause: .identityConflict)
            assertUnexecuted(await binding.undoDocument(), cause: .identityConflict)
            assertUnexecuted(await binding.redoDocument(), cause: .identityConflict)
            assertUnexecuted(await binding.retryDraft(), cause: .identityConflict)
            assertUnexecuted(await binding.discardDraft(), cause: .identityConflict)

            let replacement = EditorOwner()
            let attachment = try editors.session.attach(owner: replacement)
            let field = try editors.lease.field(.body, in: editors.session)
            let connected = try await attachment.bindAppKit(editors: [(replacement.editor, field)])
            defer { connected.disconnect() }
            XCTAssertTrue(connected.status.requiresDraftDecision)
            XCTAssertEqual(replacement.editor.string, "Saved draft")
            let discarded = await connected.discardDraft()
            guard case .noChange = discarded else { return XCTFail("Discard retained draft: \(discarded)") }
            XCTAssertTrue(connected.permitsEditing)
            XCTAssertFalse(connected.status.requiresDraftDecision)
            XCTAssertEqual(replacement.editor.string, "Saved")
            let saved = try await editors.lease.read()
            XCTAssertEqual(saved.note.body, "Saved")
            XCTAssertEqual(saved.applicationCount, 1)
        }
    }

    func testDisablingNativeRegistrationKeepsAnEditEligibleForDurableUndo() async throws {
        try await withBoundEditors { editors in
            let body = editors.body
            editors.focus(body)
            let manager = try XCTUnwrap(body.undoManager)
            manager.disableUndoRegistration()
            XCTAssertFalse(manager.isUndoRegistrationEnabled)
            try editors.insert("Draft", in: body)
            XCTAssertFalse(manager.canUndo)
            XCTAssertTrue(editors.binding.hasLiveTransaction)

            body.breakUndoCoalescing()
            manager.enableUndoRegistration()
            XCTAssertTrue(manager.isUndoRegistrationEnabled)
            try editors.insert(" suffix", in: body)
            XCTAssertTrue(manager.canUndo)
            body.undo(nil)
            XCTAssertEqual(body.string, "Draft")
            XCTAssertTrue(manager.canRedo)

            let settled = await editors.binding.commit()
            guard case .accepted = settled else { return XCTFail("Commit the draft: \(settled)") }
            XCTAssertFalse(manager.canRedo)
            let saved = try await editors.lease.read()
            XCTAssertEqual(saved.note.body, "Draft")
            XCTAssertEqual(saved.applicationCount, 1)

            body.undo(nil)
            await editors.binding.waitForOperations()
            let undone = try await editors.lease.read()
            XCTAssertEqual(undone.note.body, "")
            XCTAssertEqual(undone.applicationCount, 2)
        }
    }

    func testSecondAttachmentCannotTakeAnEditorButCanBindItsOwnEditor() async throws {
        try await withBoundEditors { editors in
            let secondOwner = EditorOwner()
            let second = try editors.session.attach(owner: secondOwner)
            defer { second.disconnect() }
            let field = try editors.lease.field(.body, in: editors.session)
            let originalManager = try XCTUnwrap(editors.body.undoManager)
            do {
                _ = try await second.bindAppKit(editors: [(editors.body, field)])
                XCTFail("An editor already owned by a presentation must refuse a second binding")
            } catch let failure as HistoryFailure {
                XCTAssertEqual(failure.cause, .invalidInput)
            }
            XCTAssertIdentical(editors.body.undoManager, originalManager)

            let secondBinding = try await second.bindAppKit(editors: [(secondOwner.editor, field)])
            XCTAssertTrue(secondBinding.permitsEditing)
            do {
                _ = try await second.bindAppKit(editors: [(NativeHistoryAppKitTextView(), field)])
                XCTFail("An attachment with an active editor must refuse a second binding")
            } catch let failure as HistoryFailure {
                XCTAssertEqual(failure.cause, .busy)
            }
            editors.focus(editors.body)
            try editors.insert("Shared", in: editors.body)
            let settled = await editors.binding.commit()
            guard case .accepted = settled else { return XCTFail("Commit through original editor: \(settled)") }
            XCTAssertEqual(secondOwner.editor.string, "Shared")
        }
    }

    private func assertUnexecuted(
        _ result: HistorySubmissionResult, cause: HistoryFailureCause,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .unexecuted(let failure) = result else {
            XCTFail("Expected an unexecuted operation but received \(result)", file: file, line: line)
            return
        }
        XCTAssertEqual(failure.cause, cause, file: file, line: line)
    }

    private func withBoundEditors(_ exercise: (BoundEditors) async throws -> Void) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sessions = HistorySessions()
        let lease = NotesDocumentLease(directory: directory)
        let session = await lease.openSession(in: sessions, mode: .create)
        do {
            let editors = try await BoundEditors(lease: lease, session: session)
            defer { editors.disconnect() }
            try await exercise(editors)
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }

    @MainActor private final class BoundEditors {
        let lease: NotesDocumentLease
        let session: HistorySession
        let owner = EditorOwner()
        var body: NativeHistoryAppKitTextView { owner.editor }
        let title = NativeHistoryAppKitTextView()
        let scratch = NativeHistoryAppKitTextView()
        let attachment: HistoryAttachment
        let binding: NativeHistoryAppKitBinding
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)

        init(lease: NotesDocumentLease, session: HistorySession) async throws {
            self.lease = lease
            self.session = session
            for editor in [title, scratch] {
                editor.isRichText = false
                editor.allowsUndo = true
            }
            attachment = try session.attach(owner: owner)
            binding = try await attachment.bindAppKit(
                editors: [(owner.editor, lease.field(.body, in: session)), (title, lease.field(.title, in: session))],
                localEditors: [scratch])
            window.isReleasedWhenClosed = false
            let view = try XCTUnwrap(window.contentView)
            for (index, editor) in [body, title, scratch].enumerated() {
                editor.frame = NSRect(x: 0, y: index * 80, width: 400, height: 80)
                view.addSubview(editor)
            }
        }

        func focus(_ editor: NativeHistoryAppKitTextView, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(window.makeFirstResponder(editor), file: file, line: line)
            XCTAssertIdentical(window.firstResponder, editor, file: file, line: line)
        }

        func insert(_ text: String, in editor: NativeHistoryAppKitTextView) throws {
            let manager = try XCTUnwrap(editor.undoManager)
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            editor.insertText(text, replacementRange: editor.selectedRange())
            manager.endUndoGrouping()
        }

        func disconnect() {
            binding.disconnect()
            window.close()
        }
    }
}
