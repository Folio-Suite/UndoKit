# Recovery, storage and concurrency

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Recover the original Command, the retained draft, or the session's storage according to what failed.

## Show the next action

Observe ``HistorySessionStatus`` when connecting a presentation. Use
`isEditingBlocked` for ordinary editing and `canUndo` and `canRedo` for the
currently available actions. The transaction snapshot is useful for scope and
generation identity. Session status includes native editing and draft decisions.

| What you observe | Next step |
| --- | --- |
| Busy delivery | Keep the owner and await the result. For native commands, await `waitForNativeOperations()` before checking status again. |
| `requiresDraftDecision` | After reconciliation, offer `retryDraft()` or `discardDraft()` for the bound draft. Discard a prepared Command only after proof of rejection or cancellation before delivery. |
| Suspended transaction | Await `session.reconcile()`. It consults authoritative evidence for the original Command and refreshes presentation as appropriate. |
| `migrationRequired` | Close the writer, coordinate the document, and upgrade the history as described in <doc:PreviewCompatibilityAndSupport>. |
| Storage unavailable | Restore access to the original document, then finish closure before reopening it. |
| Close did not reach `.closed` | Keep the session, address the issue and retry closure. The host lease may already have closed. |

> Important: Reconcile a pending delivery on the existing session before retrying
> a draft. An `.unexecuted` request never reached the host. Submit fresh intent
> only if the change is still needed.

## Acceptance is host-authoritative

The host commits domain state and its outcome receipt atomically. If a delivery
may have changed state, report unresolved until authoritative lookup establishes
acceptance or rejection. UndoKit keeps the prepared intent and original Command
identity while it reconciles. If `.accepted` arrives before presentation is ready,
check session status and finish the required refresh before enabling editing.

For example, a user types a title and then submits a rename Command. The
session settles the typing first. Other windows see the accepted title
even if the rename is rejected. If both changes succeed, each refreshes
the eligible fields in order. A field can acquire a new revision even
when the displayed text stays the same.

If the first refresh fails, the rename returns `.unexecuted`. Keep input
disabled, restore access to the host and await `session.reconcile()`.
Check the session status again. Reconciliation never submits the skipped
rename. Submit it again only if the user still wants it.

The durable samples exercise a history finalization failure after host acceptance.
The Debug control lets you close, reopen, and observe recovery of the original
receipt without a duplicate change. This exercise covers the injected failure
and graceful reopening. See <doc:PreviewCompatibilityAndSupport> for release
qualification limits.

A reopened draft requires the app to present a retry or discard decision before
ordinary editing resumes. ``HistorySessions`` retains a blocked owner even after
its presentation ends. Close that owner successfully before reacquiring its storage.

## Preserve original storage

Missing known history, corrupt bytes, an incompatible model or an identity
conflict must be refused and preserved. Do not silently replace them with empty
history or reset a generation. ``HistoryStore`` opening validates supported model
and identity before writable access; the host still coordinates external writers,
moves, document resources and copies.

For an independent document copy, capture domain data and its dependencies inside
``HistorySessionAdvanced/withCoordinatedCopy(to:capture:)``. For an already settled
synchronous package writer, see
``HistorySessionAdvanced/withSynchronousCoordinatedCopy(to:capture:)`` and
<doc:HostingYourModel>. Unresolved work or insufficient capacity can block
the copy. After capture, explicitly adopt
the copied history with the independent document's working identity. Keep a
coherent recoverable original for any supported upgrade.

## Respect actor and lifecycle ownership

Session calls and native presentation run on MainActor. A host handler can own a
different actor. Set the intended order at submission, before asynchronous encoding
begins. Each scope serializes delivery. When work in a host callback needs to trigger
another submission to that scope, schedule it from the caller after the callback returns.

Cancellation after delivery cannot retract its semantic effect. Presentation
teardown disconnects recognized callback graphs while the app retains recovery
ownership as needed. Call explicit close and await delivered work reaching a
recoverable boundary before releasing the domain lease. Confirm `.closed` even
after the last window disappears.

## Topics

### Inspect a blocked session

- ``HistorySessions``
- ``HistorySession``
- ``HistorySessionStatus``
- ``HistorySubmissionResult``

### Choose a recovery action

- ``HistoryFailure``
- ``HistoryFailureCause``
- ``HistoryFailureStage``
- ``HistoryScopeDisposition``

### Inspect storage and host evidence

- ``HistoryStore``
- ``HistoryEngine``
- ``HistoryHost``

### Preserve history across changes

- <doc:RetainedHistoryAndResources>
- <doc:PreviewCompatibilityAndSupport>
