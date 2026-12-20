<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Shared History Session and native editing

The ordinary interface is `HistorySessions` → `HistorySession` → typed
`HistoryCommands` and presentation `HistoryAttachment`s. The accepted ownership
and failure rules are in [ADR 0007](adr/0007-shared-native-history-coordination.md)
and the [session design](session-interface-design.md).

## Ownership

One application-owned collection retains one session per working History Scope.
Multiple windows attach to that owner. A host lease owns domain resources; UndoKit
owns history stores, writer arbitration, admission, field journals and recovery.
The collection retains acquisition and failed-closure owners. Detaching a view
never transfers or releases domain/history ownership.

A field declaration binds stable field and mapping identities, its current codec,
an authoritative value and opaque revision, and the typed Commands that implement
a proposed change. Settlement checks the original revision as well as the value.
The draft belongs to the History Generation in which it was captured.

## Install a Field Binding

Use an available History Attachment with no installed binding. An unavailable
attachment refuses binding with a usable `.busy` admission failure before
reading a field. Keep it available until the call returns. After a suspended
read, the session checks the attachment again before installing the binding.

For AppKit and UIKit, pass each view once across field and scratch editors.
A read in progress leaves the view free. If another attachment installs it
first, the slower batch fails with `.invalidInput` and the winner retains
its Undo route. Use distinct views to present the same field in two windows.

An initial render can precede a late failure or cancellation. Wait for the
binding to return before enabling edits. On cancellation, handle
`CancellationError` and release a presentation the host no longer needs.
When access returns, retry on an available, connected attachment.

## Live editing

There is one live native editing transaction per scope. Focus entering
another bound editor requests settlement before it can edit. On AppKit, editing end
also requests settlement. On UIKit, use explicit commit to settle on editing end
alone. Following settlement, the session retires the matching transaction's live
stack after an accepted or no-change result and successful refresh.

## Admission

Typed requests reserve their position in the ordered queue before asynchronous
encoding. Settlement of the current draft is a prerequisite in that queue. Rejection
or uncertainty stops the dependent request before it can apply an older Undo or Redo.
Later independent Commands can still proceed after a proved rejection when their
prerequisites permit it.

Native field editing and native document Undo/Redo are blocked while durable work
is waiting or executing. Existing marked composition can finish while a queued
operation waits. Closure wakes composition waiters so they can stop, then preserves
the captured draft in its journal.

Cancellation removes unprepared waiting work. Uncertainty completes queued
followers as unexecuted with recovery required. After recovery, the host can submit
fresh intent. The active operation retains its exact prepared identity and
authoritative evidence.

## Refresh after Draft Settlement

An accepted draft and a following Command are separate changes. Each
acceptance refreshes eligible fields from the host, including the opaque
revision when the displayed value is unchanged. A field with a prepared
Command or a pending draft decision keeps its evidence.

| Outcome | What the host sees |
| --- | --- |
| Explicit commit succeeds | One accepted draft and one refresh per eligible field. |
| Draft succeeds, then the Command or Undo is rejected | The draft remains visible. The dependent request returns `.rejected`. |
| Draft and Command both succeed | Two accepted changes and two successive refreshes. |
| A required read fails after draft acceptance | The receipt stands. A dependent request returns `.unexecuted` before host delivery. |

Keep editing disabled after a failed refresh. Restore access to the host,
await `session.reconcile()` and check `session.status`. Resolve any remaining
draft decision before enabling input. Submit a skipped request again only
if the user still wants it.

## Native routing

Supply the attachment's UndoManager through the application's normal document,
window or responder provider. AppKit forwards only exact recognized editor and
text-storage registrations to a dedicated live manager. UIKit retains its native
original-manager route. Both use the same field transaction policy.

Local scratch controls remain isolated, including when their own stack is empty.
Unknown registrations retain their callback graphs and block integration. Acceptance,
detachment and recognized live-stack cleanup cannot clear them. Explicit native
reconciliation requires the host to identify the authored work and reconcile its
values first.

## Recovery and closure

Field journals include scope, working identity, generation, field and mapping
identity, codec and version, base value and revision, captured value, and the
exact prepared Command. Unsupported journals block editing and their bytes
remain available for recovery.

Reopened drafts require an explicit retry/discard decision. Retry consults the exact
prepared identity. Discard cannot erase possible host effects. Failed acquisition,
journal safeguarding or closure leaves an inspectable retained owner.

Close safeguards fields, stops new admission, completes waiting requests as
unexecuted, drains active work to its durable recovery boundary, closes framework
resources, then releases the domain lease. Closing during opening cannot restore
readiness when the delayed acquisition completes. A closed session's handles and
attachments cannot act on a replacement owner.

See [AppKit](appkit-history-binding.md), [UIKit](uikit-history-binding.md), and
[SwiftUI](swiftui-appkit-history-binding.md) for presentation mechanics. Runtime
checks qualify the tested candidate only; they do not establish physical IME,
floor-OS or Intel runtime behavior.
