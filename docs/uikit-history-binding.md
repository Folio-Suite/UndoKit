<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UIKit field bindings

A window or scene attaches to one shared `HistorySession` and binds
`NativeHistoryTextView` controls to typed `HistoryField<String>` declarations.
Use `attachment.bindUIKit(editors:localEditors:)` and provide
`attachment.undoManager` through the application's normal responder path. A field
supplies authoritative value and revision reads and maps captured intent to a
registered typed Command handle. The binding installs its delegate on supplied
views and restores the prior delegate on detach when it still owns that role.

Bind only while the attachment is available. Use distinct field and scratch
views in each scene. A scene that finishes binding a shared view first keeps
its delegate and Undo route. See the [installation rules](native-editing-session-contract.md#install-a-field-binding)
for handling a failed batch.

UIKit keeps its original manager for live text Undo/Redo, including Redo at the
original value. The focused editor and keyboard assistant use that route while
the transaction is open. A focused scratch editor keeps its own local route,
including an empty stack. The shared session owns durable ordering and recovery.

Commit or focus entering a different bound editor requests settlement. Ending editing
alone can leave the draft open. Await `binding.commit()` when an explicit action
needs the settlement result. A typed Command or durable Undo/Redo first settles
the transaction. Rejection or uncertainty stops the dependent request.

Waiting or executing durable work blocks new field editing and native document
Undo/Redo. Existing marked composition can finish. `binding.commit()` returns a
busy result while a bound editor has marked text. `binding.requestCommit()` can
defer settlement until composition ends. `binding.waitForOperations()` waits for
native requests already tracked by the session. Check session status after
completion because an authoritative refresh can fail after acceptance.

Keep editors, binding, and attachment in a stable scene owner. Disconnect captures
the active draft for shared-session recovery. At the document ownership boundary,
explicit closure safeguards journals and delivered work before UndoKit releases
history storage and the domain lease. Unknown registrations require explicit host
reconciliation before the integration can release their callbacks.

For a runnable scene and installed checks, see the
[UIKit example](../Examples/DurableNotes/UIKit/README.md). The
[shared contract](native-editing-session-contract.md) describes draft recovery.
