// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import UndoKit
import XCTest

@testable import ParagraphEditor

@MainActor final class EditorTests: XCTestCase {
    func testBoldSurvivesACoordinatedSaveAndReopenWithoutLosingEmphasis() async throws {
        let book = try await openBook()
        let a = book.first.editor
        XCTAssertEqual(a.snapshot, .initial)
        a.setSelectedRange(NSRange(location: 0, length: 4))
        a.toggleBold(nil)
        XCTAssertEqual(a.snapshot.text, "Rain")
        XCTAssertEqual(a.snapshot.bold, IndexSet(0..<4))
        XCTAssertEqual(a.snapshot.emphasis, IndexSet(integer: 2))
        XCTAssertEqual(book.host.count, 0)
        XCTAssertThrowsError(try book.saveCopy())
        guard case .accepted = await book.second.attachment.commit() else {
            XCTFail("Commit failed")
            return
        }
        XCTAssertEqual(book.host.count, 1)
        let saved = try book.saveCopy()
        let expected = a.snapshot
        await book.close()
        let copy = try await openBook(existing: saved)
        XCTAssertEqual(copy.first.editor.snapshot, expected)
        _ = await copy.second.attachment.undo()
        XCTAssertEqual(copy.first.editor.snapshot, .initial)
        _ = await copy.second.attachment.redo()
        XCTAssertEqual(copy.first.editor.snapshot, expected)
        XCTAssertEqual(copy.host.count, 3)
    }

    func testKeyboardAndResponderUndoKeepRedoAtTheBaseline() async throws {
        let book = try await openBook()
        let view = book.first.editor
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: book.first.window.windowNumber, context: nil,
            characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
        view.keyDown(with: event)
        XCTAssertEqual(view.string, "Rainx")
        let undo = NSMenuItem(title: "Undo", action: #selector(ParagraphView.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(ParagraphView.redo(_:)), keyEquivalent: "Z")
        XCTAssertTrue(view.validateUserInterfaceItem(undo))
        XCTAssertTrue(book.first.window.firstResponder?.tryToPerform(#selector(ParagraphView.undo(_:)), with: undo) == true)
        XCTAssertEqual(view.snapshot, .initial)
        XCTAssertTrue(view.validateUserInterfaceItem(redo))
        XCTAssertTrue(book.first.window.firstResponder?.tryToPerform(#selector(ParagraphView.redo(_:)), with: redo) == true)
        XCTAssertEqual(view.string, "Rainx")
        XCTAssertEqual(book.host.count, 0)
        guard case .accepted = await book.second.attachment.commit() else {
            XCTFail("No edit")
            return
        }
        XCTAssertEqual(book.host.count, 1)
        XCTAssertFalse(view.live.canUndo)
    }

    func testMarkedInputProtectsTheOtherWindowAndCanFinishBeforeUndo() async throws {
        let book = try await openBook()
        _ = await book.commands.submit(.toggleFlag)
        let a = book.first.editor
        a.markReading()
        XCTAssertTrue(a.hasMarkedText())
        let follower = Task { await book.second.attachment.undo() }
        await waitUntilBusy(book)
        XCTAssertThrowsError(try book.saveCopy())
        book.second.editor.type("y")
        XCTAssertEqual(book.second.editor.string, "Rain")
        a.type("か")
        guard case .accepted = await follower.value else {
            XCTFail("Undo failed")
            return
        }
        XCTAssertFalse(a.hasMarkedText())
        XCTAssertEqual(book.host.count, 3)
        let replacement = try XCTUnwrap(book.host.record.edits.dropFirst().first)
        XCTAssertEqual(replacement.after.paragraph.text, "Rainか")
        XCTAssertTrue(book.host.page.flag)
        XCTAssertEqual(a.snapshot, .initial)
    }

    private func waitUntilBusy(_ book: Book) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while book.session.status.phase != .busy && clock.now < deadline { await Task.yield() }
        XCTAssertEqual(book.session.status.phase, .busy)
    }

    func testPasteChecksInputAndResultBeforeOpeningAnEdit() async throws {
        let book = try await openBook()
        let view = book.first.editor
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func paste(_ text: String) -> Bool {
            board.clearContents()
            guard board.setString(text, forType: .string) else { return false }
            return view.pastePlainText(from: board)
        }
        XCTAssertFalse(paste(String(repeating: "x", count: 80_000)))
        XCTAssertFalse(paste("line\nbreak"))
        XCTAssertFalse(paste(String(repeating: "x", count: Paragraph.inputLimit - 3)))
        XCTAssertFalse(book.first.attachment.hasLiveTransaction)
        XCTAssertEqual(view.snapshot, .initial)
        XCTAssertTrue(paste(String(repeating: "x", count: Paragraph.inputLimit - 4)))
        XCTAssertEqual(view.string.utf16.count, Paragraph.inputLimit)
        XCTAssertEqual(view.snapshot.emphasis, IndexSet(integer: 2))
        XCTAssertFalse(paste("z"))
        XCTAssertEqual(view.string.utf16.count, Paragraph.inputLimit)
    }

    func testRejectedCompositionBlocksACommandAndDoesNotReverseAnOlderGroup() async throws {
        let book = try await openBook()
        _ = await book.commands.submit(.toggleFlag)
        book.host.reject = true
        let editor = book.first.editor
        editor.markReading()
        let follower = Task { await book.commands.submit(.toggleFlag) }
        await waitUntilBusy(book)
        XCTAssertThrowsError(try book.saveCopy())
        editor.type("か")
        guard case .unexecuted(let failure) = await follower.value else {
            XCTFail("Rejection bypassed")
            return
        }
        XCTAssertEqual(failure.cause, .prerequisiteRejected)
        XCTAssertEqual(editor.string, "Rainか")
        XCTAssertThrowsError(try book.saveCopy())
        guard case .unexecuted = await book.second.attachment.undo() else {
            XCTFail("Reversed older group")
            return
        }
        XCTAssertTrue(book.host.page.flag)
        XCTAssertEqual(book.host.count, 1)
        _ = await book.first.attachment.discardDraft()
        XCTAssertEqual(editor.snapshot, .initial)
    }

    func testLostReplyMatchesTheAcceptedEditOnReopen() async throws {
        let book = try await openBook()
        book.first.editor.type("!")
        book.host.loseNextReply = true
        guard case .unresolved = await book.first.attachment.commit() else {
            XCTFail("Expected interruption after acceptance")
            return
        }
        let original = try Data(contentsOf: book.host.file)
        let command = try XCTUnwrap(book.host.record.edits.last?.command)
        await book.close()
        let recovered = try await openBook(existing: book.host.root)
        XCTAssertEqual(recovered.first.editor.string, "Rain!")
        XCTAssertTrue(recovered.session.status.requiresDraftDecision)
        XCTAssertThrowsError(try recovered.saveCopy())
        guard case .unexecuted = await recovered.second.attachment.undo(),
              case .unexecuted = await recovered.commands.submit(.toggleFlag)
        else {
            XCTFail("Bypassed recovery")
            return
        }
        guard case .accepted = await recovered.first.attachment.retryDraft() else {
            XCTFail("Receipt could not be reconciled")
            return
        }
        XCTAssertEqual(recovered.host.count, 1)
        XCTAssertEqual(recovered.host.record.edits.last?.command, command)
        XCTAssertEqual(try Data(contentsOf: recovered.host.file), original)
    }

    func testStaleRevisionBlocksEvenWhenTextMatches() async throws {
        let book = try await openBook()
        book.first.editor.type("!")
        book.host.record.stamp = UUID()
        try book.host.persist()
        guard case .unexecuted(let failure) = await book.second.attachment.undo() else {
            XCTFail("Stale draft accepted")
            return
        }
        XCTAssertEqual(failure.cause, .identityConflict)
        XCTAssertEqual(book.host.count, 0)
        XCTAssertThrowsError(try book.saveCopy())
        _ = await book.first.attachment.discardDraft()
        XCTAssertEqual(book.first.editor.snapshot, .initial)
    }

    func testUnknownRegistrationEvenOnTheEditorSurvivesWindowClose() async throws {
        let book = try await openBook()
        let first = book.first
        first.editor.type("!")
        weak var witness: NSObject?
        do {
            let marker = NSObject()
            witness = marker
            let manager = try XCTUnwrap(first.window.undoManager)
            manager.registerUndo(withTarget: first.editor) { [marker] _ in XCTFail("Invoked \(marker)") }
        }
        XCTAssertEqual(book.session.status.issue?.cause, .hostProtocol)
        first.window.close()
        XCTAssertNotNil(witness)
        XCTAssertThrowsError(try book.saveCopy())
        try await book.second.attachment.reconcileNativeRegistrations()
        XCTAssertNil(witness)
        _ = await book.second.attachment.discardDraft()
        XCTAssertEqual(book.host.count, 0)
    }

    func testCaptureReadsOnlyTheEditedParagraphAsTheDocumentGrows() async throws {
        var sizes = Set<Int>()
        for units in [8_192, 131_072, 1_048_576, 4_194_304] {
            let seed = try await openBook()
            let target = "Rain" + String(repeating: "x", count: 1_020)
            seed.host.record.initial.paragraph.text = target
            seed.host.record.otherParagraphs = Array(
                repeating: String(repeating: "y", count: 1_024), count: units / 1_024 - 1)
            try seed.host.persist()
            await seed.close()
            let book = try await openBook(existing: seed.host.root)
            let editor = book.first.editor
            editor.setSelectedRange(NSRange(location: 2, length: 1))
            editor.toggleBold(nil)
            XCTAssertEqual(editor.capturedUnits, 1_024)
            XCTAssertEqual(editor.snapshot.bold, IndexSet(0..<3))
            let config = try XCTUnwrap(book.session.configuration)
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: config.journalDirectory, includingPropertiesForKeys: [.fileSizeKey]))
            let entries = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
            XCTAssertEqual(entries.count, 1)
            let journal = try XCTUnwrap(entries.first)
            let bytes = try Data(contentsOf: journal).count
            sizes.insert(bytes)
            print("Document units", units, "captured", editor.capturedUnits, "journal bytes", bytes)
            _ = await book.first.attachment.discardDraft()
            await book.close()
        }
        XCTAssertEqual(sizes.count, 1)
    }

    func testMenuItemSendsBoldToTheBoundEditor() async throws {
        let book = try await openBook()
        let view = book.first.editor
        let menu = NSMenu(title: "Edit")
        let item = menu.addItem(withTitle: "Bold", action: #selector(ParagraphView.toggleBold(_:)), keyEquivalent: "b")
        item.target = view
        view.setSelectedRange(NSRange(location: 0, length: 4))
        menu.update()
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(view.snapshot.bold, IndexSet(0..<4))
        XCTAssertEqual(view.snapshot.emphasis, IndexSet(integer: 2))
        XCTAssertEqual(book.host.count, 0)
        XCTAssertTrue(book.first.attachment.hasLiveTransaction)
    }

    func testCurrentInputContextHandlesASyntheticKey() async throws {
        let book = try await openBook()
        let view = book.first.editor
        let context = try XCTUnwrap(view.inputContext)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
            windowNumber: book.first.window.windowNumber, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        XCTAssertTrue(context.handleEvent(event))
        XCTAssertTrue(book.first.attachment.hasLiveTransaction)
        XCTAssertNotEqual(view.string, "Rain")
        XCTAssertThrowsError(try book.saveCopy())
        if view.hasMarkedText() { view.unmarkText() }
        _ = await book.first.attachment.discardDraft()
        XCTAssertEqual(view.snapshot, .initial)
    }

    func testOversizedObjectiveCInputDoesNotOpenADraft() async throws {
        let book = try await openBook()
        let view = book.first.editor
        let oversized = NSMutableString(string: String(repeating: "x", count: 80_000))
        let selection = NSRange(location: NSNotFound, length: 0)
        view.insertText(oversized, replacementRange: selection)
        view.setMarkedText(oversized, selectedRange: NSRange(location: 0, length: 0), replacementRange: selection)
        view.insertText(NSAttributedString(string: oversized as String), replacementRange: selection)
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertFalse(book.first.attachment.hasLiveTransaction)
        XCTAssertEqual(view.snapshot, .initial)
        XCTAssertEqual(book.host.count, 0)
    }

    func testSuccessfulCommandFollowsConversionBeforeSave() async throws {
        let book = try await openBook()
        let editor = book.first.editor
        editor.markReading()
        let follower = Task { await book.commands.submit(.toggleFlag) }
        await waitUntilBusy(book)
        XCTAssertThrowsError(try book.saveCopy())
        editor.type("か")
        guard case .accepted = await follower.value else {
            XCTFail("Command did not settle")
            return
        }
        XCTAssertEqual(book.host.record.edits.map { $0.after.flag }, [false, true])
        XCTAssertEqual(book.host.record.edits.map { $0.after.paragraph.text }, ["Rainか", "Rainか"])
        XCTAssertEqual(book.second.editor.string, "Rainか")
        XCTAssertEqual(editor.string, "Rainか")
        XCTAssertNoThrow(try book.saveCopy())
    }

    func testEditingEndSettlesBeforeTheNextWindowEdits() async throws {
        let book = try await openBook()
        let first = book.first.editor
        first.type("!")
        NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: first)
        let limit = ContinuousClock.now + .seconds(2)
        while book.first.attachment.hasLiveTransaction && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertEqual(book.host.count, 1)
        book.second.editor.type("?")
        XCTAssertEqual(book.second.editor.string, "Rain!?")
        XCTAssertTrue(book.second.attachment.hasLiveTransaction)
    }

    private func openBook(existing: URL? = nil) async throws -> Book {
        _ = NSApplication.shared
        let root = existing ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if existing == nil {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            addTeardownBlock { try FileManager.default.removeItem(at: root) }
        }
        let book = try await Book(at: root, sessions: HistorySessions(), existing: existing != nil)
        addTeardownBlock { await book.close() }
        return book
    }
}

private extension ParagraphView {
    func type(_ text: String) {
        insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func markReading() {
        setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0),
                      replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}
