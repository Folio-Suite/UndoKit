<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Branches, checkpoints, and history retention

Retained History preserves accepted Actions and host-authored Historical
States under application policy. Ordinary Undo/Redo Availability, state
retention and detail retention can change independently. See
[retained-history ownership](adr/0002-retained-history-module-ownership.md).

## Restoration and ordinary traversal

Browsing or reconstructing retained History leaves live domain state and the
Undo/Redo Position in place. To adopt all or part of a Historical State, submit
a new host-validated Command with its `restorationOrigin`. For states A → B → C,
restoring A creates a new accepted group after C. Undo of that group returns
to C and Redo reapplies the restoration, subject to ordinary eligibility.

A new edit after Undo retires the displaced continuation's ordinary Redo
eligibility. The retained continuation is a History Branch that remains
subject to retention policy. See [historical reconstruction](history-reconstruction.md)
and [durable acceptance](durable-acceptance-contract.md).

## Reading branches

`HistoryReading.branchPage(_:after:limit:)` reads one scope on the main actor.
`HistoryEngine` and `HistorySession.advanced` provide this capability. Existing
third-party readers inherit a default that throws `.compatibility`. Existing
`historyPage` calls and their chronological cursors keep their meaning.

| Query | Order and stopping rule |
| --- | --- |
| `.ancestry(from:)` | Start at the active position for nil or the position after the given acceptance. Follow proven parents toward the root. |
| `.children(parent:)` | Return direct continuations of an original Command in creation order. With nil, inspect Commands without a stored parent key. Check each link before drawing a root. |
| `.tips` | Examine a bounded window of original Commands, newest first. Return only those with no known retained child. An empty page can still have a continuation. |
| `.checkpoints` | Return metadata in sequence order and resolve each saved state's logical position using its accepted predecessor. |
| `.gaps` | Return known missing accepted intervals in sequence order. A checkpoint or rejected request can consume a sequence without creating a gap. |

The read identity identifies the acceptance chronology. The current logical
position follows the original Command for a Redo and that Command's parent for
an Undo. A new restoration links to the position it followed and separately
names its origin. Session-only Undo targets can have IDs without retained nodes.

Queries reuse the existing store format. New Commands keep their proven parent
even after consolidation disables the ordinary fast traversal links. Some
older stores lack those links. An unavailable link ends that path. A tip
describes the known retained edges only. Never fill in a missing relationship
by sorting sequence numbers. For repeated forks without a parent key, the
reader can prove a return to a known baseline by counting recorded Commands,
Redos and Undos over a gap-free interval. A nonzero depth cannot identify a
missing parent. Check `ancestryStart` even on an empty page to distinguish
the requested start from the live position.

A cursor belongs to one open reader, query, generation, committed version and
observed position. Discard partial results on `.identityConflict`. Reads acquire
no holds. A node marked `.fromCurrent` has no known structural gap on the
reverse route. Validate the actual [Recovery Plan](history-reconstruction.md)
and its effects before using the state. A held state can remain usable despite
an intervening gap.

## Undo depth and eligibility

`HistoryLimits.maxUndoGroups` bounds ordinary Undo and Redo together in
complete original groups. Compensation and reapplication are accepted records
linked to an original group, so repeated Undo/Redo does not spend a new
original group slot. Whole-group reversal and reapplication are atomic.

A hold or checkpoint can preserve material beyond the Undo allowance.
Accessing that material for live editing requires a new restoration Command.
Rejection of an inverse creates an invalidation boundary that ordinary
traversal cannot cross. See [durable acceptance](durable-acceptance-contract.md).

## Checkpoints and separate retention holds

A Checkpoint records coherent host-provided state and references to the host
resources needed to interpret it. The host secures those resources first.
Create a state hold to preserve the checkpoint and its dependencies. Create
a detail hold to protect an inclusive interval of accepted groups. A removed
acceptance gap prevents creating a detail hold over that interval. Ordinary
sequence gaps from checkpoints or rejected requests are allowed.

Holds persist in the current History Generation across store closure.
Releasing a hold leaves overlapping protection in place. A Recovery Plan
adds temporary protection for its required material. Release the plan when
finished or abandoned. See [Retained history, checkpoints and resources](../UndoKit/UndoKit.docc/RetainedHistoryAndResources.md).

## Host policy and safe pruning

Call `consolidateHistory(through:policy:)` at an idle usable boundary. Supply
an existing coherent checkpoint as the boundary. UndoKit removes eligible
groups and unprotected checkpoints preceding it in bounded atomic passes.
Keep additional checkpoint IDs explicitly in the policy for each pass or use
a durable state hold. The application chooses when to run consolidation.

The target number of detailed groups is advisory. Ordinary depth, current
structural position, related groups, holds and active plans can prevent reaching
it. Inspect `targetUnmet` and `hasMore` separately. A pass can exhaust all
eligible material without meeting the target. Hard capacity can refuse new
admission while protections are in force. See
[store capacity](store-lifecycle-contract.md#capacity-and-maintenance).

## Consolidation and historical gaps

Consolidation stays within the current generation. It marks removed accepted
transitions as gaps and retains compact accepted receipts for deduplication.
A checkpoint can still supply its complete state after earlier detail has
been pruned. Reject reconstruction across a gap when the plan depends on
those transitions.

History reference deletion is atomic with the corresponding pruning pass.
Use the fenced required-object operation for destructive host cleanup.
See the [retention implementation notes](retention-implementation.md).
