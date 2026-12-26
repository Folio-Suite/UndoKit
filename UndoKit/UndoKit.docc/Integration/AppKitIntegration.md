# Add history to an AppKit window

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Bind native text views to a document's typed operations and route the window's UndoManager.

Start with the `NoteDocument` wrapper in <doc:FirstUndoGroup>. Create one
presentation owner per window, sharing that wrapper when two windows show the
same document. This example binds the body field; the runnable app also binds a
title and demonstrates a local scratch editor.

## Connect the editor

```swift
import AppKit
import DurableNotesCore
import UndoKit

@MainActor final class NoteWindow: NSWindow {
    weak var historyManager: UndoManager?
    override var undoManager: UndoManager? { historyManager }
    @objc func undo(_ sender: Any?) { historyManager?.undo() }
    @objc func redo(_ sender: Any?) { historyManager?.redo() }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) { return historyManager?.canUndo ?? false }
        if item.action == #selector(redo(_:)) { return historyManager?.canRedo ?? false }
        return super.validateUserInterfaceItem(item)
    }
}

@MainActor final class NoteWindowHistory {
    private enum ConnectionError: Error {
        case connectionInProgress
    }

    let editor = NativeHistoryAppKitTextView()
    private(set) var attachment: HistoryAttachment?
    private(set) var binding: NativeHistoryAppKitBinding?

    func connect(document: NoteDocument, window: NoteWindow) async throws {
        if attachment != nil {
            guard binding != nil else { throw ConnectionError.connectionInProgress }
            return
        }
        editor.isRichText = false
        editor.allowsUndo = true
        let attachment = try document.history.attach(owner: self)
        self.attachment = attachment
        do {
            let body = try document.lease.field(.body, in: document.history)
            binding = try await attachment.bindAppKit(editors: [(editor, body)])
        } catch {
            attachment.disconnect()
            self.attachment = nil
            throw error
        }
        window.historyManager = attachment.undoManager
    }

    func disconnect() {
        binding?.disconnect()
        binding = nil
        attachment?.disconnect()
        attachment = nil
    }
}
```

Retain `NoteWindowHistory` in your window controller. Place its `editor` inside an
`NSScrollView` and install that scroll view in the window's content view. For an
`NSDocument` app, provide the same attachment manager through the document's
normal UndoManager route instead of inventing another manager.

A repeated call after binding succeeds returns normally. An overlapping call
throws `ConnectionError.connectionInProgress`; wait for the original call to
finish before retrying or connecting this presentation owner to another document.

Keep `attachment.isAvailable` true while binding. If access is already
unavailable, the call throws a busy failure before reading the field. If
access changes during a read, the binding checks again before installation.
A late failure can leave text visible. Wait for a successful binding before
enabling input.

Give each window its own views, including scratch editors. Two windows can
share a field. If they compete for one view, the first installation to finish
keeps it and the other batch fails with `.invalidInput`. The winner keeps its
Undo route.

The field declaration reads the authoritative value **and revision** and maps a
proposed string to the same `NoteChange` operation used by the rename button.
Let AppKit handle live Undo through the binding. Avoid registering a second
set of Undo callbacks for the same typing.

## Commit and report readiness

Await `binding.commit()` at an explicit **Commit typing** action. A bound editor's
editing-end notification outside a SwiftUI remount can also queue settlement.
Native Undo group closure can refresh Undo availability during live typing.

Observe `HistorySessionStatus` through `session.attach(owner:statusDidChange:)`
when connecting. Use `binding.permitsEditing` and the status to update controls
and explain busy/recovery states. Preserve marked text while composition finishes;
do not overwrite a live draft from a background model refresh.

### Close one window or the document

Before closing a window, settle its editing and handle rejection or recovery
visibly. Then disconnect its presentation. If it was the last owner of the
**document**, explicitly await session closure and check `.closed`.

## Try it

In the [AppKit sample](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes),
type, use Cmd-Z/Shift-Cmd-Z, commit, then close and reopen. A local scratch editor
uses its own history. Its empty Undo stack leaves document Undo untouched.
Two windows for the same document share session ordering, and
two different documents keep independent scopes.

## Topics

- ``HistoryAttachment``
- ``HistoryField``
- <doc:RecoveryAndStorage>
