<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Store lifecycle and safe capacity

The host chooses where History belongs and coordinates domain files and
resources. UndoKit owns the history database, draft journals and store
lifecycle. The public interface has no Core Data model or context to manage.
See [private persistence](adr/0009-private-persistence.md) and
[Recovery, storage and concurrency](../UndoKit/UndoKit.docc/RecoveryAndStorage.md).

## Placement, registration and ownership

Choose an explicit history file beside or within the document, or use
`HistoryStore.applicationSupportURL(storeName:namespace:)` for app-owned history.
The Application Support helper uses the bundle identifier unless the host
supplies a namespace. Both the namespace and store name must be safe single
path components. Register the actual location and keep it stable for reopening.

A physical store can contain multiple History Scopes. Each has its own order,
availability and retention policy. They share the writer lock and store
capacity. Keep one `HistorySessions` collection in the app and attach each
presentation to its shared working scope. See the
[shared session interface](session-interface-design.md).

## Identity, creation and opening

A working identity identifies the store instance independently of its URL,
scope and generation. Preserve it across moves or renames. Use `.create` for a
new history file at an unused path and `.existing` when the registered history
must already exist. Scope creation and reopening can be selected independently
inside an existing store.

Opening validates history compatibility and identity before writable loading.
Keep the original evidence if opening reports missing, inaccessible, corrupt
or incompatible history. Opening never silently substitutes an empty store.
For read-only inspection, `HistoryStore` captures a committed history snapshot.
Reopen to inspect subsequent commits. Coordinate external writes and replacement
during capture.

Supply the optional `HistorySessionSetup.acceptedTokens` callback when domain
and history storage can become mismatched. It verifies the domain's active
generation and returns authoritative accepted token identities for the scope.
UndoKit compares them with finalized and pending records before ordinary
recovery proceeds. See [Connect your own model](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md).

## Copying, saving and restoration

Use `withCoordinatedCopy(to:capture:)` at a settled boundary for a portable copy.
UndoKit captures a closed SQLite file at an unused destination and fences
admission across the physical store while the callback captures matching host
content and required resources. The session route also checks that native drafts
are settled across its scopes. Unresolved work blocks an ordinary copy.
Do not mutate or close the store from the callback. A failed host capture can
leave a completed history file at the destination. Keep it separate from usable
document copies.

To adopt the closed copy independently, use `.independentCopy(sourceWorkingIdentity:)`
with a new working identity. Scope, generation and historical identities survive
adoption. The host sets up corresponding domain resources and receipts and
commits its own document save. Restoring historical content uses a new Command.
See [historical reconstruction](history-reconstruction.md).

### Synchronous package writers

Use `session.advanced.withSynchronousCoordinatedCopy(to:capture:)` when the
document system supplies a staging directory during a synchronous write.
The [package writer example](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md#stage-a-synchronous-document-save)
uses the existing History Session. Keep the source and destination under
exclusive host coordination. Choose a fresh package separate from the original.

1. Before entering the writer, await `settleEditing()` on each scope. Check
   the result and resolve outstanding drafts or uncertain receipts. Keep all
   scopes in the store open. A closed scope could have a separate Draft Journal.
2. Pass an unused local history URL inside the staging directory. Busy scopes,
   open edits, admission, reconciliation, another maintenance operation or a
   detached scope prevent capture. There is no wait for other actor work.
3. The callback writes matching domain state, receipts and resources for every
   scope. UndoKit refuses new history mutations and native edits across the store.
   Leave the history URL, its SQLite sidecars and owner path unused. UndoKit
   rechecks native readiness and the destination before creating the closed
   history file **last**. An unexpected Undo registration during the callback
   blocks completion until the host reconciles it and retries.
4. Only a successful return permits publication. The host owns cancellation
   after admission, publication and cleanup. A callback error propagates before
   the history write. A later database or capacity error may leave staged host
   files. Discard the whole attempt and retry with fresh staging after addressing
   the failure. A file's presence alone never establishes success.

The host supplies matching receipts for every scope. UndoKit checks for
pending operations during capture. It compares host receipts with history
on opening when the host provides `acceptedTokens`.

The callback, readiness and capacity checks, database save and closed
SQLite copy all perform synchronous work on the main actor. Prefer
`withCoordinatedCopy(to:capture:)` when the host needs to suspend or the work
would be too expensive inside a document writer. It still copies the database
synchronously, then awaits the host callback. When staging early, verify the
document revision again before publication.

#### Example capture cost

On an Apple M3 Pro with macOS 27.2.1, Xcode 27.2 and a Release build, 11 local
writes after 100 accepted single-member edits took a median **11.18 ms**
(range 10.31–25.30 ms). One temporary package held **1,326,003 logical bytes**.
That included a 253,952-byte closed database, 23,475 bytes of JSON document
and receipt data and a 1,048,576-byte asset. Each sample timed the synchronous
call including host file copies. Directory setup, settlement, verification,
publication and cleanup were outside the timer. These are completed staging
sizes. Filesystem allocation, transient SQLite work and peak space can differ.

Reproduce with
`UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh -c release --filter HistorySynchronousCopyTests/testRepeatedPackageWrites`.
Measure the host's own packages before choosing this path.

## Closing, readers and failure isolation

Close explicitly when the document ends. Pending work that never began is
reported as unexecuted. Delivered work reaches a recoverable boundary before
UndoKit releases history ownership and closes the host lease. Durable unresolved
evidence can survive success and be reconciled on reopen. Confirm `.closed`
after awaiting session closure. Keep the owner and address its issue if closure
is blocked. Presentation detachment leaves the document's recovery owner in place.

Recovery Plan handles are valid for their open scope session. Release them when
finished, and create new plans after reopening. Explicit Retention Holds persist
across closure in their generation. An unresolved scope can be suspended
independently. A failed physical store write path can block all its scopes.

## Compatibility and recovery

The published 0.2.0 model reports `migrationRequired`. With writers closed,
coordinate the host document and both paths, then migrate to a distinct
destination. UndoKit validates the destination before retiring the original
SQLite family into a sibling `.retired` directory. Retry an interrupted
retirement with the same paths and working identity. Reopen with the matching
host receipts. Keep the archive with its matching domain snapshot through
migration and verification. The host preserves its own payload codecs,
document compatibility and required resources. See
[compatibility and support](../UndoKit/UndoKit.docc/PreviewCompatibilityAndSupport.md).

## Recording, checkpoints and omission

Recording Off preserves durable preparation and reconciliation. The first
accepted delivery while Off creates a gap in durable traversal. Inverse
effects from Off deliveries remain usable within the open session while
eligible. Earlier retained history stays subject to its retention policy and
checkpoint creation remains available. Re-enable recording at a settled
boundary with a coherent host baseline and its resources. UndoKit records
the baseline as a checkpoint. See
[Retained history, checkpoints and resources](../UndoKit/UndoKit.docc/RetainedHistoryAndResources.md).

Use `clearHistory(adopting:resources:)` only at a settled boundary without an
active Recovery Plan. Supply coherent current host state and secure its
resources. UndoKit retires the scope's old generation, including its holds
and ordinary Undo/Redo position, and records the new baseline checkpoint.
Reconnect native bindings and reacquire typed handles afterward.

If outcome evidence is irrecoverable, establish current domain reality
independently and call `resetUnresolvedHistory(adopting:resources:quarantineAt:)`.
It requires unresolved work and an unused quarantine path. UndoKit copies
the entire history store, including pending evidence, before changing the
affected generation. The copy can remain if establishing the new baseline
fails. Keep it as recovery evidence. Neither operation edits host-owned
domain files. See [durable acceptance](durable-acceptance-contract.md).

## Capacity and maintenance

`HistoryLimits` enforces hard admission and capacity bounds. Preparation
accounts for database and SQLite sidecar sizes and reserves estimated write
space for accepted effects. A full store can refuse a new mutation before
host delivery. Capacity admission does not run consolidation or revoke
holds. Schedule authorized consolidation through the retention capability.
An unmet advisory retention target alone cannot refuse an edit. See the
[retention contract](history-retention-contract.md).

Full copies require room for the source and an estimated destination.
Capacity checks can still be followed by a failed write. Preserve recoverable
state and report the failure. Account separately for host resource bytes,
draft journals and copies when planning an application storage budget.
Consult the [production scale protocol](production-scale.md) for measured
workloads.
