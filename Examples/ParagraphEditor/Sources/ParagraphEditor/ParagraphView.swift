// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import UndoKit

/// A single paragraph owns its text storage. No document string is consulted on input.
@MainActor final class ParagraphView: NSTextView {
    private static let meaning = NSAttributedString.Key("ParagraphEditor.emphasis")
    let live = UndoManager()
    weak var attachment: HistoryAttachment?
    weak var binding: HistoryFieldBinding<Paragraph>?
    private var writing = false
    private var beforeComposition: Paragraph?
    private(set) var capturedUnits = 0

    var snapshot: Paragraph {
        guard let storage = textStorage else { return .initial }
        capturedUnits = storage.length
        var value = Paragraph(text: storage.string)
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            let offsets = range.location..<NSMaxRange(range)
            if let font = attributes[.font] as? NSFont,
               NSFontManager.shared.traits(of: font).contains(.boldFontMask) {
                value.bold.insert(integersIn: offsets)
            }
            if attributes[Self.meaning] != nil { value.emphasis.insert(integersIn: offsets) }
        }
        return value
    }

    func display(_ value: Paragraph) {
        let regular = NSFont.systemFont(ofSize: 20)
        let string = NSMutableAttributedString(
            string: value.text, attributes: [.font: regular, .foregroundColor: NSColor.labelColor])
        for range in value.bold.rangeView {
            string.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 20), range: NSRange(range))
        }
        for range in value.emphasis.rangeView {
            string.addAttributes([Self.meaning: true, .underlineStyle: NSUnderlineStyle.single.rawValue],
                                 range: NSRange(range))
        }
        textStorage?.setAttributedString(string)
        setSelectedRange(NSRange(location: string.length, length: 0))
        typingAttributes = [.font: regular, .foregroundColor: NSColor.labelColor]
    }

    func retire() {
        live.removeAllActions()
        beforeComposition = nil
    }

    @discardableResult private func change(_ mutation: () -> Void) -> Bool {
        guard !writing, let binding else { return false }
        return binding.performEdit {
            let before = beforeComposition ?? snapshot
            writing = true
            defer { writing = false }
            mutation()
            if hasMarkedText() {
                beforeComposition = before
            } else {
                beforeComposition = nil
                if snapshot != before {
                    live.beginUndoGrouping()
                    registerInverse(before)
                    live.endUndoGrouping()
                }
            }
        }
    }

    private func registerInverse(_ paragraph: Paragraph) {
        live.registerUndo(withTarget: self) { editor in
            editor.registerInverse(editor.snapshot)
            editor.display(paragraph)
        }
    }

    @objc func toggleBold(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, !hasMarkedText() else { return }
        change {
            guard shouldChangeText(in: range, replacementString: nil) else { return }
            let allBold = snapshot.bold.contains(integersIn: range.location..<NSMaxRange(range))
            let font = allBold ? NSFont.systemFont(ofSize: 20) : NSFont.boldSystemFont(ofSize: 20)
            textStorage?.addAttribute(.font, value: font, range: range)
            didChangeText()
        }
    }

    private func route(undo: Bool) {
        guard let attachment, !hasMarkedText() else { return }
        if attachment.hasLiveTransaction {
            _ = binding?.performEdit {
                if undo { live.undo() } else { live.redo() }
            }
        } else if undo {
            attachment.undoManager.undo()
        } else {
            attachment.undoManager.redo()
        }
    }

    @objc func undo(_ sender: Any?) { route(undo: true) }
    @objc func redo(_ sender: Any?) { route(undo: false) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let manager = attachment?.hasLiveTransaction == true ? live : attachment?.undoManager
        switch item.action {
        case #selector(undo(_:)): return !hasMarkedText() && manager?.canUndo == true
        case #selector(redo(_:)): return !hasMarkedText() && manager?.canRedo == true
        case #selector(toggleBold(_:)): return !hasMarkedText() && selectedRange().length > 0
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // Check the replacement before taking an inverse or asking AppKit to copy text.
    private func permits(_ input: Any, replacing range: NSRange) -> Bool {
        let limit = Paragraph.inputLimit
        let text: String
        if let rich = input as? NSAttributedString {
            guard rich.length <= limit else { return false }
            text = rich.string
        } else if type(of: input) == String.self, let plain = input as? String {
            text = plain
        } else if let string = input as? NSString {
            // Bridging a mutable NSString can copy its entire backing storage.
            guard string.length <= limit else { return false }
            text = string as String
        } else { return false }
        let count = text.utf16.prefix(limit + 1).count
        let target = range.location == NSNotFound ? (hasMarkedText() ? markedRange() : selectedRange()) : range
        let length = textStorage?.length ?? 0
        guard count <= limit, target.location >= 0, target.location <= length, target.length >= 0,
              target.length <= length - target.location, length - target.length + count <= limit else { return false }
        return text.rangeOfCharacter(from: .newlines) == nil
    }

    override func insertText(_ input: Any, replacementRange range: NSRange) {
        guard permits(input, replacing: range) else { return }
        if writing { super.insertText(input, replacementRange: range) }
        else { change { super.insertText(input, replacementRange: range) } }
    }

    override func deleteBackward(_ sender: Any?) {
        change { super.deleteBackward(sender) }
    }

    override func deleteForward(_ sender: Any?) {
        change { super.deleteForward(sender) }
    }

    override func setMarkedText(_ input: Any, selectedRange selection: NSRange, replacementRange range: NSRange) {
        guard permits(input, replacing: range) else { return }
        if writing { super.setMarkedText(input, selectedRange: selection, replacementRange: range) }
        else { change { super.setMarkedText(input, selectedRange: selection, replacementRange: range) } }
    }

    override func unmarkText() {
        if writing || !hasMarkedText() { super.unmarkText() }
        else { change { super.unmarkText() } }
    }

    override func paste(_ sender: Any?) { _ = pastePlainText(from: .general) }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    func pastePlainText(from board: NSPasteboard) -> Bool {
        // The pasteboard provider may materialize its data. Cap it before decoding
        // into a String, copying attributes or creating an Undo snapshot here.
        let range = selectedRange()
        guard !hasMarkedText(), let data = board.data(forType: .string),
              data.count <= Paragraph.inputLimit * 4,
              let text = String(data: data, encoding: .utf8), permits(text, replacing: range) else { return false }
        return change { super.insertText(text, replacementRange: range) }
    }

    // Only mutations admitted by change(_:) reach AppKit. Reject other editing paths.
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        writing && super.shouldChangeText(in: range, replacementString: replacementString)
    }

    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        writing && super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings)
    }
}
