// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import UndoKit

@main @MainActor struct Demo {
    static func main() {
        let app = NSApplication.shared
        let delegate = DemoDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class DemoDelegate: NSObject, NSApplicationDelegate {
    private var book: Book?
    private var closing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        Task {
            do {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ParagraphEditor-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                let document = try await Book(at: root)
                book = document
                print("Scratch document", root.path)
                document.first.window.center()
                let origin = document.first.window.frame.origin
                document.second.window.setFrameOrigin(NSPoint(x: origin.x + 40, y: origin.y - 225))
                document.second.window.orderFront(nil)
                document.first.window.makeKeyAndOrderFront(nil)
                NSApp.activate()
                report("Ready")
            } catch {
                NSApp.presentError(error)
                NSApp.terminate(nil)
            }
        }
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            bar.addItem(item)
            let result = NSMenu(title: title)
            item.submenu = result
            return result
        }
        menu("Paragraph Editor").addItem(
            withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = menu("Edit")
        edit.addItem(withTitle: "Undo", action: #selector(ParagraphView.undo(_:)), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: #selector(ParagraphView.redo(_:)), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste Plain Text", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Bold", action: #selector(ParagraphView.toggleBold(_:)), keyEquivalent: "b")
        let document = menu("Document")
        document.addItem(withTitle: "Commit", action: #selector(commit), keyEquivalent: "k").target = self
        document.addItem(withTitle: "Undo Group", action: #selector(undoGroup), keyEquivalent: "").target = self
        document.addItem(withTitle: "Toggle Flag", action: #selector(toggle), keyEquivalent: "g").target = self
        document.addItem(withTitle: "Save Copy", action: #selector(save), keyEquivalent: "s").target = self
        document.addItem(withTitle: "Discard Draft", action: #selector(discard), keyEquivalent: "").target = self
        NSApp.mainMenu = bar
    }

    private var current: HistoryAttachment? {
        guard let book else { return nil }
        return NSApp.keyWindow === book.second.window ? book.second.attachment : book.first.attachment
    }

    private func report(_ message: String) {
        guard let book else { return }
        let state = "\(message) · \(book.host.count) changes · flag \(book.host.page.flag ? "on" : "off")"
        book.first.window.title = "A · " + state
        book.second.window.title = "B · " + state
        print(state)
    }

    @objc private func save() {
        guard let book else { return }
        do {
            print("Copy", try book.saveCopy().path)
            report("Saved")
        } catch { report("Save refused") }
    }

    @objc private func commit() {
        guard let current else { return }
        Task { report(String(describing: await current.commit())) }
    }
    @objc private func undoGroup() {
        guard let current else { return }
        Task { report(String(describing: await current.undo())) }
    }
    @objc private func toggle() {
        guard let book else { return }
        Task { report(String(describing: await book.commands.submit(.toggleFlag))) }
    }
    @objc private func discard() {
        guard let current else { return }
        Task { report(String(describing: await current.discardDraft())) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let book else { return .terminateNow }
        guard !closing else { return .terminateLater }
        closing = true
        Task {
            await book.close()
            closing = false
            sender.reply(toApplicationShouldTerminate: book.session.status.phase == .closed)
        }
        return .terminateLater
    }
}
