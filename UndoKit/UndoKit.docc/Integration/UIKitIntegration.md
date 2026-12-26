# Add history to a UIKit scene

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Keep a native text view and its history binding with the scene's document presentation.

Use the `NoteDocument` wrapper from <doc:FirstUndoGroup>. The application owns its
``HistorySessions`` collection; the scene/controller owns an attachment. Share a
document owner between scenes that intentionally edit the same History Scope.

## Connect the editor and responder

```swift
import UIKit
import DurableNotesCore
import UndoKit

@MainActor final class NoteViewController: UIViewController {
    private enum ConnectionError: Error {
        case connectionInProgress
    }

    let editor = NativeHistoryTextView()
    private(set) var attachment: HistoryAttachment?
    private(set) var binding: NativeHistoryUIKitBinding?
    override var undoManager: UndoManager? { attachment?.undoManager }
    override var canBecomeFirstResponder: Bool { true }

    override func loadView() {
        view = editor
        editor.accessibilityLabel = "Note body"
    }

    func connect(document: NoteDocument) async throws {
        if attachment != nil {
            guard binding != nil else { throw ConnectionError.connectionInProgress }
            return
        }
        loadViewIfNeeded()
        let attachment = try document.history.attach(owner: self)
        self.attachment = attachment
        do {
            let body = try document.lease.field(.body, in: document.history)
            binding = try await attachment.bindUIKit(editors: [(editor, body)])
        } catch {
            attachment.disconnect()
            self.attachment = nil
            throw error
        }
    }

    func disconnect() {
        binding?.disconnect()
        binding = nil
        attachment?.disconnect()
        attachment = nil
    }
}
```

Present the controller in your scene's window and retain the document owner in
your scene/application model. The native text view supplies UndoKit's manager
while UIKit owns typing, selection, paste, marked composition and live Undo/Redo.
Your explicit application controls can await `attachment.undo()` and `redo()`.

A repeated call after binding succeeds returns normally. An overlapping call
throws `ConnectionError.connectionInProgress`; wait for the original call to
finish before retrying or connecting this presentation owner to another document.

Keep `attachment.isAvailable` true while binding. If access is already
unavailable, the call throws a busy failure before reading the field. If
access changes during a read, the binding checks again before installation.
A late failure can leave text visible. Wait for a successful binding before
enabling input.

Give each scene its own views, including scratch editors. Two scenes can
share a field. If they compete for one view, the first installation to finish
keeps it and the other batch fails with `.invalidInput`. This also protects
the winning delegate.

Keep the binding's delegate and input hooks installed. Use its `permitsEditing`
status for your own controls as well; native input admission is enforced by the
binding. A pending result does not grant a newly presented editor permission to
change the document.

## Commit, background and reopen

Use `await binding.commit()` for a Save or Commit action, then inspect the result
and session status before proceeding. When another editor bound to the same session
begins editing, its focus boundary can queue settlement of the preceding draft.

> Important: Losing focus alone can leave a draft live. Await `binding.commit()`
> when your UI needs a definite settlement result regardless of focus.

### Preserve work when a scene enters the background

On backgrounding or loss of protected-data access, preserve pending effects.
Stop admitting new UI work, give in-flight work a
bounded background opportunity to reach a recoverable boundary, and retain a
blocked owner if closure cannot finish. On return, close that owner successfully
before reacquiring returned storage with `.existing`.

The [UIKit sample](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/UIKit)
contains the complete scene lifecycle and protected-data handling. Start there
for production lifecycle wiring; the controller above intentionally shows only
the editor integration. Simulator observations do not establish physical locking,
hardware-keyboard or IME behavior.

## Topics

- ``HistoryAttachment``
- ``HistorySessionStatus``
- <doc:RecoveryAndStorage>
