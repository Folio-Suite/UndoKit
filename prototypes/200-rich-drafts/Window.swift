// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
@testable import UndoKit

// A single identified paragraph occupies its own NSTextStorage. Offset indexes are UTF-16.
// This script drives only the edit entry points below. Other input paths are unqualified.
@MainActor final class RainView: NSTextView {
    weak var bridge: Window?
    var admitted = false
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        admitted && super.shouldChangeText(in: range, replacementString: replacementString)
    }
    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        admitted && super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings)
    }
    @objc func undo(_ sender: Any?) { bridge?.route(undo: true) }
    @objc func redo(_ sender: Any?) { bridge?.route(undo: false) }
    static let meaning = NSAttributedString.Key("example.semanticEmphasis")
    static func extract(_ store: NSAttributedString) -> Ink {
        var ink = Ink(text: store.string, bold: [], emphasis: [])
        store.enumerateAttributes(in: NSRange(location: 0, length: store.length)) { attributes, range, _ in
            let offsets = range.location..<NSMaxRange(range)
            if let font = attributes[.font] as? NSFont,
               NSFontManager.shared.traits(of: font).contains(.boldFontMask) {
                ink.bold.append(contentsOf: offsets)
            }
            if attributes[meaning] != nil { ink.emphasis.append(contentsOf: offsets) }
        }
        return ink
    }
    var ink: Ink { Self.extract(textStorage!) }
    func paint(_ value: Ink) {
        let text = NSMutableAttributedString(string: value.text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        for i in value.bold {
            text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: i, length: 1))
        }
        for i in value.emphasis {
            text.addAttribute(Self.meaning, value: "accent", range: NSRange(location: i, length: 1))
        }
        textStorage!.setAttributedString(text)
        setSelectedRange(NSRange(location: text.length, length: 0))
    }
}

@MainActor final class Window: NSObject, NSWindowDelegate, HistoryNativePlatformAdapter {
    let view = RainView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 160),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let attachmentID: UUID
    let control = UUID()
    let coordinator: HistoryNativeCoordinator
    var available = true
    // No external caller receives this manager from NSTextView. Only our own snapshots enter it.
    private let live = UndoManager()
    var undoManager: UndoManager { coordinator.undoManager }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoManager }
    var stack: String { "\(live.canUndo ? "U" : "-")\(live.canRedo ? "R" : "-")" }
    private var beforeComposition: Ink?
    init(_ attachment: HistoryAttachment, field: HistoryField<String>) async throws {
        attachmentID = attachment.id
        coordinator = attachment.session.nativeCoordinator
        super.init()
        live.groupsByEvent = false
        view.bridge = self
        view.isRichText = true
        view.allowsUndo = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = view
        window.makeFirstResponder(view)
        print("AppKit", "view manager", view.undoManager != nil, "window routes", window.undoManager === undoManager)
        let wire = try await coordinator.register(field)
        view.paint(try Ink.decode(wire))
        attachment.platform = self
        coordinator.register(self)
        coordinator.restoreTransaction(attachment: attachmentID, control: control, field: field.id)
    }
    func capture(control: UUID) -> (value: String, composing: Bool)? {
        control == self.control ? (view.ink.wire, view.hasMarkedText()) : nil
    }
    func render(field: String, value: String) {
        if field == "p7" { view.paint(try! Ink.decode(value)) }
    }
    func publishAvailability() {}
    func liveManager(control: UUID) -> UndoManager? { control == self.control ? live : nil }
    func retire(transaction: UUID) {
        view.breakUndoCoalescing()
        live.removeAllActions()
        beforeComposition = nil
    }
    func detach() { view.bridge = nil; window.close() }

    private func begin() -> Bool {
        coordinator.beginChange(attachment: attachmentID, control: control,
                                field: "p7", composing: view.hasMarkedText())
    }
    func publish() {
        coordinator.changed(attachment: attachmentID, control: control, field: "p7",
                            value: view.ink.wire, composing: view.hasMarkedText())
    }
    func change(_ action: (RainView) -> Void) {
        guard begin() else { print("mutation refused before editing"); return }
        let prior = beforeComposition ?? view.ink
        view.admitted = true
        action(view)
        view.admitted = false
        if view.hasMarkedText() {
            beforeComposition = prior
        } else {
            beforeComposition = nil
            if prior != view.ink {
                live.beginUndoGrouping()
                inverse(prior)
                live.endUndoGrouping()
            }
        }
        publish()
    }
    private func inverse(_ target: Ink) {
        live.registerUndo(withTarget: self) { owner in
            owner.inverse(owner.view.ink)
            owner.view.paint(target)
        }
    }
    func route(undo: Bool) {
        guard !view.hasMarkedText() else { return }
        guard coordinator.hasLiveTransaction(attachment: attachmentID) else {
            if undo { undoManager.undo() } else { undoManager.redo() }
            return
        }
        guard (undo ? live.canUndo : live.canRedo), begin() else { return }
        if undo { live.undo() } else { live.redo() }
        publish()
    }
    func weight() {
        change { editor in
            let range = NSRange(location: 0, length: 4)
            editor.setSelectedRange(range)
            guard editor.shouldChangeText(in: range, replacementString: nil) else { return }
            editor.textStorage!.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: range)
            editor.didChangeText()
        }
    }
    func type(_ text: String) {
        change { editor in
            let range = editor.hasMarkedText() ? editor.markedRange() : NSRange(location: editor.textStorage!.length, length: 0)
            editor.insertText(text, replacementRange: range)
        }
    }
    func mark() {
        change { editor in
            editor.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: editor.textStorage!.length, length: 0))
        }
    }
}
