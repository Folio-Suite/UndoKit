// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit

@MainActor final class RegistrationLog: UndoManager {
    weak var editor: NSTextView?
    var destinations = [String]()
    private func log(_ target: Any, _ path: String) {
        let identity: String
        if target as AnyObject === editor { identity = "view" }
        else if target as AnyObject === editor?.textStorage { identity = "storage" }
        else { identity = "other" }
        destinations.append("\(path)/\(identity)")
    }
    override func prepare(withInvocationTarget target: Any) -> Any {
        log(target, "invocation")
        return super.prepare(withInvocationTarget: target)
    }
    override func __registerUndoWithTarget(_ target: Any, handler: @escaping @MainActor @Sendable (Any) -> Void) {
        log(target, "block")
        super.__registerUndoWithTarget(target, handler: handler)
    }
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        log(target, "selector")
        super.registerUndo(withTarget: target, selector: selector, object: anObject)
    }
}
@MainActor final class RainView: NSTextView {
    let live = RegistrationLog()
    override var undoManager: UndoManager? { live }
    func show(_ label: String) {
        print(label, ink, "marked", hasMarkedText(), "undo", live.canUndo, "redo", live.canRedo,
              "registrations", live.destinations)
        live.destinations.removeAll()
    }
}

@MainActor extension NSTextView {
    private var meaning: NSAttributedString.Key { .init("example.semanticEmphasis") }
    var ink: Ink {
        let store = textStorage!
        var value = Ink(text: string, bold: [], emphasis: [])
        for offset in 0..<store.length {
            if let font = store.attribute(.font, at: offset, effectiveRange: nil) as? NSFont,
               NSFontManager.shared.traits(of: font).contains(.boldFontMask) {
                value.bold.append(offset)
            }
            if store.attribute(meaning, at: offset, effectiveRange: nil) != nil {
                value.emphasis.append(offset)
            }
        }
        return value
    }
    func paint(_ value: Ink) {
        let contents = NSMutableAttributedString(string: value.text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
        for index in value.bold {
            contents.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: index, length: 1))
        }
        for index in value.emphasis {
            contents.addAttribute(meaning, value: "accent", range: NSRange(location: index, length: 1))
        }
        textStorage!.setAttributedString(contents)
        setSelectedRange(NSRange(location: contents.length, length: 0))
    }
    func group(_ action: () -> Void) {
        let manager = undoManager!
        manager.groupsByEvent = false
        breakUndoCoalescing()
        manager.beginUndoGrouping()
        action()
        manager.endUndoGrouping()
    }
    func weight() {
        let range = NSRange(location: 0, length: 4)
        setSelectedRange(range)
        group {
            guard shouldChangeText(in: range, replacementString: nil) else {
                print("style refused")
                return
            }
            textStorage!.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: range)
            didChangeText()
        }
    }
}

@MainActor func mount(_ view: NSTextView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    view.isRichText = true
    view.allowsUndo = true
    window.contentView = view
    precondition(window.makeFirstResponder(view))
    return window
}
