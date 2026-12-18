// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
@testable import UndoKit

@main struct Probe {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let action = CommandLine.arguments[2]
        print("\n==", action, "==")
        if action == "measure" { try await measure(root); return }
        let desk = try await Desk(root, existing: ["retry", "reopen"].contains(action))
        let a = desk.a, paper = desk.paper
        desk.show("open")
        switch action {
        case "live":
            a.type("!"); desk.show("type")
            a.weight(); desk.show("format")
            a.view.undo(nil); desk.show("live undo")
            a.view.undo(nil); desk.show("live undo")
            a.view.redo(nil); desk.show("live redo")
            a.view.redo(nil); desk.show("live redo")
            try desk.saveB()
            desk.show("commit " + result(await desk.first.commit()))
            try desk.saveB()
        case "style":
            a.weight(); desk.show("style alone")
            desk.show("B settle " + result(await desk.second.commit()))
            try desk.saveB()
        case "reopen":
            desk.show("B durable undo " + result(await desk.second.undo()))
            desk.show("B durable redo " + result(await desk.second.redo()))
        case "composeUndo", "composeCommand", "refuseUndo", "refuseCommand":
            desk.show("seed older group " + result(await desk.commands.submit(.toggleFlag)))
            paper.reject = action.hasPrefix("refuse")
            a.mark(); desk.show("marked")
            let follower = Task { @MainActor in
                if action.hasSuffix("Undo") { return await desk.second.undo() }
                return await desk.commands.submit(.toggleFlag)
            }
            for _ in 0..<2000 {
                if !desk.session.nativeCoordinator.compositionWaiters.isEmpty { break }
                await Task.yield()
            }
            print("composition waiters", desk.session.nativeCoordinator.compositionWaiters.count)
            desk.show("B request during composition")
            try desk.saveB()
            desk.b.type("X"); desk.show("B attempted edit")
            a.type("か"); desk.show("finish marking")
            desk.show("B follower " + result(await follower.value))
            try desk.saveB()
            if paper.reject {
                try await desk.requestsB()
                desk.show("explicit discard " + result(await desk.first.discardDraft()))
            }
        case "stale":
            a.weight(); desk.show("draft")
            paper.record.stamp = UUID()
            try paper.persist()
            desk.show("host advanced revision without text change")
            try await desk.requestsB()
            desk.show("discard " + result(await desk.first.discardDraft()))
        case "before", "after":
            a.weight(); desk.show("draft persisted")
            if action == "before" {
                print("stop before preparation")
                fflush(nil)
                _exit(0)
            }
            paper.interrupt = true
            desk.show("unexpected reply " + result(await desk.first.commit()))
        case "retry":
            let prior = try Data(contentsOf: paper.file)
            let identity = desk.session.nativeCoordinator.fields["p7"]?.prepared?.id
            if let identity {
                print("prepared", identity, "matches host receipt", paper.record.edits.last?.command == identity)
            }
            try await desk.requestsB()
            desk.show("retry " + result(await desk.first.retryDraft()))
            print("host file unchanged by recovery", try Data(contentsOf: paper.file) == prior)
            try desk.saveB()
        case "unknown":
            a.weight(); desk.show("draft")
            weak var held: NSObject?
            weak var other: NSObject?
            let foreign = NSObject()
            do {
                let witness = NSObject()
                let marker = NSObject()
                held = witness
                other = marker
                a.window.undoManager!.registerUndo(withTarget: a.view) { [witness] _ in
                    print("unexpected callback invoked", witness)
                }
                a.window.undoManager!.registerUndo(withTarget: foreign) { [marker] _ in
                    print("unexpected foreign callback invoked", marker)
                }
            }
            desk.show("unrelated callback targeting A")
            try await desk.requestsB()
            desk.first.disconnect()
            desk.show("detach A")
            print("editor and foreign callbacks retained", held != nil, other != nil)
            // This deliberately inert callback has no domain effect. Certify only after inspection.
            try await desk.second.reconcileNativeRegistrations()
            print("retained after host certification", held != nil, other != nil)
            withExtendedLifetime(foreign) {}
            desk.show("explicit discard " + result(await desk.second.discardDraft()))
        case "oversize", "writeFailure":
            var full = Ink.start
            full.text += String(repeating: "x", count: 4096 - full.bytes.count)
            a.change { $0.paint(full) }
            desk.show("at cap \(a.view.ink.bytes.count)")
            let old = desk.evidence
            let directory = desk.journal.deletingLastPathComponent().path
            if action == "writeFailure" {
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
                a.change { $0.paint(.init(text: "Drip", bold: [0], emphasis: [2])) }
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
            } else {
                full.text += "y"
                a.change { $0.paint(full) }
            }
            desk.show("next capture \(a.view.ink.bytes.count)")
            print("prior journal intact", old != nil && old == desk.evidence)
            try await desk.requestsB()
            print("still intact", old != nil && old == desk.evidence)
            desk.show("explicit discard " + result(await desk.second.discardDraft()))
        default: throw CocoaError(.fileReadUnknown)
        }
        await desk.close()
    }
}
