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
