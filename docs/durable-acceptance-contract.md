<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Durable acceptance and interruption recovery

UndoKit coordinates one history transaction at a time in each History Scope.
The host owns semantic validation, domain effects, compensation and
authoritative outcomes. UndoKit owns bounded admission, durable preparation,
history finalization, ordering and recovery. See
[transaction ownership](adr/0001-transaction-module-ownership.md) and
[typed host adaptation](adr/0003-host-adaptation-module-ownership.md).

## Host outcome contract

Treat the complete delivery as one semantic operation. Verify all members
against current domain state and atomically commit their effect with the
delivery's `HistoryToken` and enough evidence to rebuild the accepted outcome.
Undo and Redo also receive their own tokens. A group spanning operation
families requires a paired atomic executor and authoritative outcome lookup.
UndoKit stores its transaction and the host commits its own domain operation
separately. See [Connect your own model](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md).

- **Accepted** proves that the complete group took effect. Return one effect per
  delivered member, in the received order, with usable Undo and Redo inputs
  and any required resources.
- **Rejected** proves that no member took effect. No Action is created.
- **Unresolved** means available evidence cannot establish either outcome.
  Use it after a timeout, thrown write or missing receipt if effects may have
  occurred. Only report a usable delivery failure when the host can prove it
  stopped before effects.

An accepted host outcome and a finalized submission are separate boundaries.
A malformed accepted outcome or failed history save can suspend the scope
after the domain state has changed. Preserve evidence and reconcile.
UndoKit does not automatically reapply or compensate that effect.

## Identity and retry

A lower-level `HistoryCommand` binds an ID and a canonical Intent Fingerprint in
one scope and generation. The fingerprint must contain 1 to 4,096 bytes and
cover the complete ordered intent independently of stored-byte integrity.
Keep the identity, fingerprint and members for an exact retry. A repeat
with a different fingerprint fails with an identity conflict. The host
looks up outcomes by the complete token, including the assigned sequence.

Consolidation and Recording Off retain compact accepted receipts for
deduplication within the generation. An exact retry can find an earlier
receipt even if the detailed group is gone or capacity would block new
admission. Ordinary typed submissions create new intent. Recover
possibly delivered work through `reconcile()` or reopen with the original
host evidence. See the [typed operation contracts](typed-interface-contract.md).

## Serialized transaction lifecycle

| Last durable evidence | Safe continuation |
| --- | --- |
| Prepared | Delivery has yet to start. Reopen can close the preparation as cancelled. |
| Delivery started | Invoke authoritative outcome lookup. Delivery may have stopped before the callback or after its domain commit. |
| Acceptance or rejection pending | Finalize the saved decision, including any required inverse invalidation. |
| Unresolved | Preserve the original evidence and keep delivery suspended until reconciliation or explicit reset. |
| Finalized | Report the stored result without another delivery. |

UndoKit commits preparation and the delivery-started marker separately, in
that order, before calling the host. Reconciliation consults the last durable
stage. If another save fails, retain the history and host evidence for
recovery. An unresolved transaction fences its own scope. A failed shared
write path can suspend every scope on the physical store.

## Cancellation, rejection and failure

Cancellation can remove work that is still waiting. After delivery may have
begun, preserve the transaction and its evidence even if the caller cancels.
Same-scope host callbacks must return before awaiting new work on their scope.
Report verified no-effect as rejection, including when the host intentionally
declines an edit.

Use the cause, stage and disposition of a `HistoryFailure` to select recovery.
The typed submission result distinguishes `unexecuted`, `failed` and
`unresolved`. An unexecuted request can be submitted as fresh intent after
addressing the failure. An unresolved result requires the original outcome
evidence. A failure to finalize history alone cannot establish a domain
rejection. See [Recovery, storage and concurrency](../UndoKit/UndoKit.docc/RecoveryAndStorage.md).

## Actions, compensation and invalidation

Recorded Undo and Redo create new Actions and link them to the original group.
Deliver a complete group atomically and use UndoKit's supplied member order.
A rejected inverse invalidates its target group. UndoKit persists the
invalidation before exposing later availability and stops traversal at the
invalidation boundary. A value that happens to return to an earlier state
does not restore eligibility.

## Capacity and dependencies

`HistoryLimits` sets hard bounds on queued requests, group members, payload
bytes and physical store usage. Command payload bytes and the aggregate bytes
for each direction of accepted effect evidence must fit their respective
budgets. An effect can name up to 1,000 distinct resource references and a
delivery up to 10,000, with aggregate key bytes also bounded. UndoKit checks
capacity and reserves for bounded effects before invoking the host. The host
must verify that its accepted evidence fits before committing its effect.

Keep large domain objects in host-owned Retention Stores and secure the
objects or versions required by accepted effects and historical states.
UndoKit stores bounded reference keys. See the
[retention contract](history-retention-contract.md) and
[retention implementation notes](retention-implementation.md).

## Host-assisted recovery

Restore missing access, capacity, resources or codec support before retrying
the affected operation. If an authoritative outcome is irrecoverable, the
host can establish coherent current domain state independently and explicitly
reset the scope into a new generation after quarantine. Ordinary clearing
requires settled work. See [store lifecycle and safe capacity](store-lifecycle-contract.md).
