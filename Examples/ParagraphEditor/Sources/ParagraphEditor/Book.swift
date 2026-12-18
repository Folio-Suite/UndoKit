// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import UndoKit

@MainActor final class Book {
    private let sessions = HistorySessions()
    let host: DocumentHost
    let session: HistorySession
    let commands: HistoryCommands<Intent>
    let first: Presentation
    let second: Presentation

    init(at root: URL, existing: Bool = false) async throws {
        let host = DocumentHost(root)
        self.host = host
        (session, commands) = try await host.connect(sessions, mode: existing ? .existing : .create)
        let field = HistoryField<Paragraph>(
            id: "p7", mappingID: "paragraph.v1", codec: Paragraph.codec, commands: commands,
            read: { HistoryFieldSnapshot(value: host.page.paragraph, revision: host.revision) },
            makeCommands: { base, proposal in
                base.value == proposal ? [] : [.replace("p7", base.revision, proposal)]
            })
        first = try await Presentation(session, field: field, name: "A")
        second = try await Presentation(session, field: field, name: "B")
    }

    @discardableResult func saveCopy() throws -> URL {
        let files = FileManager.default
        let stage = host.root.appendingPathComponent(UUID().uuidString)
        let saved = host.root.appendingPathComponent("Saved-" + UUID().uuidString)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
            try session.advanced.withSynchronousCoordinatedCopy(
                to: stage.appendingPathComponent("History.sqlite")
            ) { _ in
                try files.copyItem(at: self.host.file, to: stage.appendingPathComponent(self.host.file.lastPathComponent))
            }
            try files.moveItem(at: stage, to: saved)
            return saved
        } catch {
            try? files.removeItem(at: stage)
            throw error
        }
    }

    func close() async {
        guard session.status.phase != .closed else { return }
        await sessions.closeAll()
        guard session.status.phase == .closed else { return }
        first.window.close()
        second.window.close()
    }
}

@MainActor final class Presentation: NSObject, NSWindowDelegate {
    let editor = ParagraphView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 164),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let attachment: HistoryAttachment

    init(_ session: HistorySession, field: HistoryField<Paragraph>, name: String) async throws {
        attachment = try session.attach(owner: window)
        super.init()
        window.title = "Paragraph 7 · Window " + name
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = editor
        editor.isRichText = true
        editor.allowsUndo = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.textContainerInset = NSSize(width: 16, height: 18)
        editor.live.groupsByEvent = false
        editor.live.levelsOfUndo = 64
        editor.attachment = attachment
        let view = editor
        editor.binding = try await attachment.bindField(
            field, liveUndoManager: view.live, capture: { (view.snapshot, view.hasMarkedText()) },
            render: { view.display($0) }, retireLiveEdits: { view.retire() })
        window.makeFirstResponder(editor)
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { attachment.undoManager }
    func windowWillClose(_ notification: Notification) { attachment.disconnect() }
}
