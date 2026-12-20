<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# AppKit field bindings

Attach each window to its shared `HistorySession`, then bind
`NativeHistoryAppKitTextView` controls to `HistoryField<String>` declarations.
Each declaration reads its authoritative value/revision and creates typed semantic
Commands from that exact base. The host no longer captures a whole-document draft
or owns a parallel store/engine lifecycle.

```swift
let attachment = try session.attach(owner: controller,
    statusDidChange: { owner, status in owner.show(status) })
let binding = try await attachment.bindAppKit(
    editors: [(controller.titleEditor, titleField),
              (controller.bodyEditor, bodyField)],
    localEditors: [controller.scratchEditor])
```

Wait for an available attachment before binding. Give each window its own
field and scratch views. If another window installs one of them during a
field read, the whole batch fails. Follow the [installation rules](native-editing-session-contract.md#install-a-field-binding)
before enabling input.

Supply `attachment.undoManager` through the normal window, document, or responder
provider. The window owner retains its editors, attachment, and binding. Standard
Edit menu actions and keyboard commands use the native responder chain.

Registrations targeting the bound editor or its text storage go to a dedicated
live manager. AppKit still owns event grouping, coalescing, selection, and marked
text. Use typed Commands for application edits so those edits enter durable history.

Live Undo/Redo uses that stack even when Undo reaches the original value and
only Redo is available. Scratch focus stays on the scratch editor's own stack,
including when it is empty.

Commit, editing end, and focus entering another bound editor request settlement
through the session's ordered queue. A submitted semantic Command or explicit
document Undo/Redo first settles the live transaction. Rejection or uncertainty
stops that dependent request. A SwiftUI remount can suppress its editing-end
notification as a settlement boundary.

Await `binding.commit()` for a submission result. It returns a busy result
while a bound editor has marked text. The synchronous `binding.requestCommit()`
can defer settlement until composition finishes. For responder operations that
already queued work, `binding.waitForOperations()` waits for those requests.
An accepted receipt can precede a failed refresh. Check session status before
re-enabling editing. Unknown registrations block the integration until the host
has reconciled their effects and certified that their callbacks can be released.

Presentation detach releases its bindings while the application collection retains
the session and recovery evidence. Close the session only at the domain ownership
boundary. See the [shared contract](native-editing-session-contract.md) and
[Durable Notes](../Examples/DurableNotes/README.md) for recovery and runtime checks.
