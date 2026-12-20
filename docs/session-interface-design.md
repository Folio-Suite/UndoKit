<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Shared History Session interface

One History Session coordinates admission, native drafts and recovery for a
working History Scope. Its ownership and presentation boundaries follow
[ADR 0007](adr/0007-shared-native-history-coordination.md).

## Ordinary integration

Keep an application-owned `HistorySessions` collection. Open one session for an
independently owned document or scope, and use the same session from all of its
presentations. Obtain `HistoryCommands` handles from the registered operation
declarations. Native text bindings settle into the same typed operations used
by other application edits. See the [first Undo Group walkthrough](../UndoKit/UndoKit.docc/FirstUndoGroup.md)
and [typed operation contracts](typed-interface-contract.md).

For a draft backed by a `HistoryField`, read the authoritative value and its
revision together. Settlement compares the current snapshot with the saved
base before mapping the proposed value to Commands. An unchanged value can
have a newer revision. UndoKit journals the base and captured proposal along
with the working identity, scope, History Generation, field and mapping
identities, codec and version. The journal also preserves any prepared Command
needed to resolve the draft.

## Ownership and locality

| Owner | Responsibilities |
| --- | --- |
| `HistorySessions` | Retains opening, active, closing and blocked sessions, registers working scope identities and shares physical stores among scopes. |
| `HistorySession` | Coordinates admission, generation changes, draft settlement, Undo/Redo and recovery for one working scope. |
| Host lease and operation handlers | Own domain access, semantic validation, atomic effects and receipts, canonical intent and resource policy. |
| `HistoryAttachment` | Observes shared status and connects native Undo/Redo routing for one presentation. |
| Platform adapter | Manages native control behavior, live Undo and registration handling. |

Scope ownership is keyed by working identity and scope. An independent copy
has a new working identity. Canonical URL lookup and the physical store writer
lock prevent competing writers from opening the same store through aliases.
Distinct scopes can share a store when their working identity and limits agree.

The collection retains the owner and lease before acquisition. Opening can
expose inspectable opening, suspended or blocked state. An explicit close
requested during opening waits for acquisition and recovery to leave their
activity boundary before releasing resources. Closing safeguards drafts, stops
waiting requests as unexecuted and waits for active history work to reach a
recoverable boundary. UndoKit releases the session's history resources before
calling the host lease's close method.

After awaiting `session.close()`, check for `.closed`. A blocked close retains
its owner and issue so the application can address the failure and retry.
Durably preserved unresolved work can survive successful closure and be
reconciled on reopen. Disconnecting an attachment ends its presentation
connection. The collection still owns document history and recovery.
See the [store lifecycle contract](store-lifecycle-contract.md) and
[recovery guidance](../UndoKit/UndoKit.docc/RecoveryAndStorage.md).

## Ordering, failure and isolation

The transaction queue admits ordinary typed edits, native settlement and
durable Undo/Redo. Reconciliation and advanced mutations use the same
activity and admission fences. Queue limits apply before delivery.
Transferable submissions reserve admission order and bind their generation
before asynchronous encoding starts. Actor-local Commands are encoded on
their handler before the session receives them. See the
[typed operation contracts](typed-interface-contract.md).

A prerequisite native draft settles before dependent work reaches the host.
If settlement fails or is rejected, the dependent invocation stops.
Each acceptance has its own [authoritative refresh](native-editing-session-contract.md#refresh-after-draft-settlement).
A failed read after draft acceptance preserves the receipt and stops the
dependent request before delivery.
Independent Commands are validated by the host when each is delivered. Use
a single atomic group for operations that must succeed together.

Closing, cancellation or an unresolved outcome can stop queued requests
that never reached delivery. An unresolved operation retains its evidence and
prevents further delivery. UndoKit reports the affected waiting requests as
unexecuted and recovery consults the original authoritative host outcome.
Review the user's current intent before submitting a fresh request.

Use `HistorySession.status` to drive a presentation's readiness and Undo/Redo
Availability. It combines the engine snapshot with native Undo/Redo and draft
decisions. An accepted result confirms that UndoKit finalized the transaction.
A subsequent failed refresh can still block the editing presentation.
Reacquire typed handles and reconnect native bindings after retiring a
History Generation.

## Native and advanced seams

Supply the attachment's UndoManager through the app's native responder
routing. Its live stack handles unsettled typing, and durable Undo/Redo use
the shared session. Only one native editing transaction is active in a
scope. Focus transfer must first settle that transaction, including when the
new editor belongs to another window. Native admission preserves input needed
to complete existing marked-text composition.

UndoKit preserves unexplained registrations and blocks affected work until
the host explicitly certifies that it reviewed the callbacks and their domain
effects. Keep unrelated scratch editors on their own native UndoManager.
See the [native editing session contract](native-editing-session-contract.md).

Read, retention, recovery, copy and whole-scope controls are available
through `HistorySession.advanced`. Store-wide maintenance fences affected
scopes and their native drafts. A lower-level integration can own its scope
with `HistoryStore` and `HistoryEngine` directly. One working scope can have
only one live owner. See the [retained history contract](history-retention-contract.md)
and [store lifecycle contract](store-lifecycle-contract.md).

## Source navigation

| Path | Responsibilities |
| --- | --- |
| `UndoKit/Interface/Application/` | Sessions, typed handles, attachments and public platform entry points. |
| `UndoKit/Interface/Hosting/` | Codecs, typed handler contracts and operation declarations. |
| `UndoKit/Interface/Advanced/` | Focused session controls and lower-level transaction, storage and retained-history interfaces. |
| `UndoKit/Modules/Sessions/` | Session and shared history-store ownership and presentation status. |
| `UndoKit/Modules/NativeEditing/` | Native draft settlement, journals and platform adapters. |
| `UndoKit/Modules/HostAdaptation/` | Codec validation and envelopes, typed delivery and family routing. |
| `UndoKit/Modules/Transactions/` | Transaction admission, durable preparation, delivery and reconciliation. |
| `UndoKit/Modules/Storage/` and `UndoKit/Modules/RetainedHistory/` | Store policy and retained-history operations. |
| `UndoKitPersistence/` | Private Core Data model, store mechanics and queries. |
