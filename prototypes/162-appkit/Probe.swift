// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
import UndoKit

@MainActor func resultName(_ result: HistorySubmissionResult) -> String {
    switch result {
    case .accepted: return "accepted"
    case .noChange: return "noChange"
    case .rejected: return "rejected"
    case .failed(let failure), .unresolved(let failure), .unexecuted(let failure): return "\(failure.cause)"
    @unknown default: return "unknown"
    }
}

@main struct Probe {
    @MainActor static func main() async throws {
        print("Can a host-owned rich editor settle a formatting edit without losing meaning or live Redo?")
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PROTOTYPE-wipe-me-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = UUID(), working = UUID()
        let owners = HistorySessions()
        let paper = Paper(root)
        let (session, commands) = try await paper.connect(owners, scope: scope, working: working, mode: .create)
        let view = RainView()
        view.live.editor = view
        let window = mount(view)
        view.paint(paper.value)
        view.show("baseline")
        view.group { view.insertText("!", replacementRange: view.selectedRange()) }
        view.show("typing")
        view.weight()
        view.show("format")
        let changed = view.ink
        for label in ["undo format", "undo typing"] {
            if view.live.canUndo { view.live.undo() }
            view.show(label)
        }
        for label in ["redo typing", "redo format"] {
            if view.live.canRedo { view.live.redo() }
            view.show(label)
        }
        print("live restored", view.ink == changed, "deliveries", paper.revision)
        print("unbound settle", resultName(await session.settleEditing()), "revision", paper.revision,
              "draft decision", session.status.requiresDraftDecision)
        let result = await commands.submit(Intent(revision: 0, value: view.ink))
        print("settle", resultName(result), "revision", paper.revision, paper.value)
        if case .accepted = result, session.status.phase == .ready, paper.value == view.ink {
            view.live.removeAllActions()
        }
        view.show("after refresh")
        let undo = await session.undo()
        view.paint(paper.value)
        print("durable undo", resultName(undo), "revision", paper.revision, paper.value, "baseline", paper.value == .start)
        window.close()
        await owners.closeAll()

        let reopened = Paper(root)
        let (next, edits) = try await reopened.connect(owners, scope: scope, working: working, mode: .existing)
        let redo = await next.redo()
        print("durable redo", resultName(redo), "revision", reopened.revision, reopened.value, "match", reopened.value == changed)
        let stale = await edits.submit(Intent(revision: 1, value: .start))
        print("stale edit", resultName(stale), "revision", reopened.revision, reopened.value)
        let styleWindow = mount(view)
        view.paint(reopened.value)
        // Start from a real mixed-weight baseline. Only formatting will change.
        print("restore mix", resultName(await next.undo()), "revision", reopened.revision)
        view.paint(reopened.value)
        let mixed = view.ink
        view.weight()
        let styled = view.ink
        view.show("style only")
        print("text equal", styled.text == mixed.text, "rich equal", styled == mixed)
        let refused = await edits.submit(Intent(revision: 2, value: styled))
        print("obsolete revision, equal value", resultName(refused), "revision", reopened.revision,
              "live undo retained", view.live.canUndo)
        let accepted = await edits.submit(Intent(revision: reopened.revision, value: styled))
        print("style only settlement", resultName(accepted), "revision", reopened.revision, reopened.value)
        if case .accepted = accepted, next.status.phase == .ready, reopened.value == styled {
            view.live.removeAllActions()
        }
        // Deliberately omit the host gate. Can a different window's durable Undo skip this live draft?
        view.setSelectedRange(NSRange(location: 4, length: 0))
        view.group { view.insertText("?", replacementRange: view.selectedRange()) }
        view.show("unbound draft before direct session Undo")
        let older = await next.undo()
        print("durable undo with unbound draft", resultName(older), "restored mixed", reopened.value == mixed,
              "host", reopened.value, "screen", view.ink, "live undo", view.live.canUndo)
        // Explicitly abandon the synthetic conflicting edit before the next experiment.
        view.breakUndoCoalescing()
        view.live.removeAllActions()
        view.paint(reopened.value)
        view.weight()
        print("before dropping unbound edit", view.ink, "host", reopened.value)
        styleWindow.close()
        await owners.closeAll()
        let control = Paper(root)
        let (stock, stockCommands) = try await control.connect(owners, scope: scope, working: working, mode: .existing)
        print("after dropping unbound edit", "restored proposal", control.value == styled,
              "draft decision", stock.status.requiresDraftDecision)
        try await stringControl(stock, stockCommands, control)
        await owners.closeAll()
    }

    @MainActor static func stringControl(_ session: HistorySession, _ commands: HistoryCommands<Intent>,
                                        _ paper: Paper) async throws {
        let owner = NSObject()
        let attachment = try session.attach(owner: owner)
        let editor = NativeHistoryAppKitTextView()
        editor.isRichText = true
        editor.allowsUndo = true
        let field = HistoryField<String>(id: "body", mappingID: "text.v1", codec: .json(), commands: commands,
            read: { HistoryFieldSnapshot(value: paper.value.text, revision: Data(String(paper.revision).utf8)) },
            makeCommands: { base, text in
                print("string mapper", base.value, text, "text equal", base.value == text)
                if text == base.value { return [] }
                return [Intent(revision: Int(String(decoding: base.revision, as: UTF8.self))!,
                               value: Ink(text: text, bold: [], emphasis: []))]
            })
        let binding = try await attachment.bindAppKit(editors: [(editor, field)])
        let window = mount(editor)
        editor.paint(paper.value)
        let manager = editor.undoManager!
        let start = paper.revision
        editor.weight()
        print("stock formatted", editor.ink, "live", binding.hasLiveTransaction, "canUndo", manager.canUndo)
        if manager.canUndo { manager.undo() }
        print("stock live Undo", editor.ink, "canRedo", manager.canRedo)
        if manager.canRedo { manager.redo() }
        print("stock live Redo", editor.ink)
        let result = await binding.commit()
        print("stock settlement", resultName(result), "writes", paper.revision - start,
              "live", binding.hasLiveTransaction, "screen", editor.ink, "host", paper.value)

        editor.paint(paper.value)
        editor.weight()
        // Deliberate contract violation. A non-text callback targets the actual editor.
        weak var retained: NSObject?
        do {
            let marker = NSObject()
            retained = marker
            editor.group {
                manager.registerUndo(withTarget: editor) { [marker] _ in
                    print("unrelated callback unexpectedly invoked", marker)
                }
            }
        }
        print("unrelated callback on editor", "retained", retained != nil, "editing", binding.permitsEditing)
        let second = await binding.commit()
        print("second settlement", resultName(second), "unrelated callback retained", retained != nil)
        let unexpected = NSObject()
        manager.registerUndo(withTarget: unexpected) { _ in print("unexpected callback ran") }
        print("unexpected target", String(describing: session.status.issue?.cause), "editing", binding.permitsEditing)
        // The synthetic callback has no domain effect. Certify it only after the observation.
        try await session.reconcileNativeRegistrations()
        binding.disconnect()
        window.close()
        withExtendedLifetime(owner) {}
    }
}
