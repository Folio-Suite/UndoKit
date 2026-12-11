# Connect your own model

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Replace the example's domain host while keeping session and presentation wiring.

The platform guides use `DurableNotesCore` so the storage and recovery contract is
runnable rather than hidden behind placeholders. Your app supplies the equivalent
of its `NoteChange`, `DurableNotesHost` and `NotesDocumentLease`. You do not need to
adopt its JSON datastore or expose UndoKit's storage internals.

## Define one semantic operation

A Command describes **intent**, such as replacing a title only if it still has
an expected value. An effect records enough information to undo and redo an
accepted change. They can be the same Swift type, as in Durable Notes, or different
types. Keep them transferable when using ``HistoryOperation``.

Register each operation once with a stable family, versioned codecs, actual host
handler and canonical Intent Fingerprint. This excerpt is the sample's declaration,
created after opening its domain host:

```swift
import CryptoKit
import Foundation
import DurableNotesCore
import UndoKit

func noteOperation<Handler: HistoryOperationHandler>(
    handler: Handler
) throws -> HistoryOperation<NoteChange>
where Handler.Command == NoteChange, Handler.Effect == NoteChange {
    try HistoryOperation(
        operation: "durable-notes.change",
        commandCodec: .json(), effectCodec: .json(), handler: handler,
        fingerprint: { changes in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return Data(SHA256.hash(data: try encoder.encode(changes)))
        },
        metadata: { changes in
            let name = changes.count == 1 ? changes[0].field.rawValue : "note"
            return HistoryOperationMetadata(presentation: HistoryPayload(
                family: "durable-notes.action", data: Data(name.utf8)))
        })
}
```

This sample metadata uses `durable-notes.action` with `title`, `body` or `note`
as its data. A host can decode it to localized menu names through the session's
optional native action-name resolver; UndoKit stores and returns the payload
without interpreting it.

Keep this declaration and its handler for the session lifetime. Recreating a
lookalike operation for each button press does not preserve registration identity.
Get `session.commands(for: operation)` once, then pass that typed handle to your
editing code. Durable Notes hashes the ordered changes, including each field and
its expected and replacement values. Sorting the JSON keys gives repeatable input
to SHA-256, and the fingerprint stays 32 bytes for any note length. Retries of a
prepared Command must retain its original fingerprint.

## Apply effects and receipts together

Implement ``HistoryOperationHandler`` on an actor, or
``MainActorHistoryOperationHandler`` when the domain belongs on MainActor. Both
provide `apply`, `undo`, `redo` and authoritative `outcome(for:)` lookup.

For each delivered group:

1. Look up its complete token in your durable receipt store. If it already has an
   outcome, return that outcome without applying effects again.
2. Validate **all** members against the current domain state.
3. Commit the group's complete effect and token-bound receipt atomically in your
   own datastore. Never accept a partial group.
4. Return the corresponding typed effects, preserving each delivered member ID.

Undo and Redo are new deliveries with their own tokens. Their effects and receipts
follow the same atomicity rule. For a mixed-family atomic group, provide the paired
atomic executor/outcome callbacks in ``HistorySessionSetup``; independent family
callbacks cannot establish a shared atomic commit.

The sample uses a local writer lock and coordinates each save with other file
coordinator participants. Within one accessor it compares the current file with
its last saved bytes, then atomically replaces the note and receipts together.
A Core Data host can compare its domain revision and commit effects and receipts
in the same domain transaction.

If a write might have succeeded, return `.unresolved` until authoritative lookup
can prove its outcome. A timeout or thrown write is not proof of rejection.
The sample reloads its file before answering recovery lookup. After a restart,
an absent receipt alone leaves a possibly delivered Command unresolved.

## Give the session a domain lease

A ``HistoryHostLease`` acquires and releases only your domain resources. Its
initializer must not acquire them: the application collection retains ownership
**before** calling `open`. Use the asynchronous configure closure when operation
setup needs the opened host, as shown in <doc:FirstUndoGroup>.

The returned ``HistorySessionSetup`` names the history URL, stable scope and
working identity and registered operations. UndoKit opens/closes its own storage
and journals, then releases the domain lease after successful closure. A failed
close keeps the responsible owner. Reuse the same lease when reopening an already
live document; prefer sharing the document wrapper rather than opening it twice.

When a document and its history can sync independently, supply `acceptedTokens`
in the setup. Verify the document's active generation and return its accepted
receipts for that scope. UndoKit compares their identities with finalized and
pending history before recovery. This opt-in check reads receipt identities
once per scope opening, including accepted Commands that were pruned or ran
with recording off. Hosts that discard those receipts need another way to
establish that they opened a matching pair.

## Map native fields

A ``HistoryField`` declares a stable field ID and mapping ID, codec, typed handle,
authoritative value/revision read and a mapping from the base snapshot plus
proposed value to Commands. Return an empty array for a known no-op. Equal visible
values are not enough to establish that the authoritative revision is unchanged.

The sample uses its application counter as the revision because all its accepted
changes pass through one writer. Use your domain's real revision scheme when
other writers or external edits are possible. Bind this field through the native
platform adapters; they handle draft capture, settlement and refresh.

## Keep ordinary call sites small

A rename button should submit a typed rename. It should not assemble payloads,
manage a retry identity, take a whole-document snapshot or open its own history
store. Use ``HistoryStore``/``HistoryEngine`` directly only for a deliberately
lower-level integration; do not open a competing owner beneath a shared session.

## Source to study

- [Domain model and Commands](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/Note.swift)
- [Atomic host and receipts](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/DurableNotesHost.swift)
- [Lease, operation registration and field mapping](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/NotesDocumentLease.swift)

## Topics

- ``HistoryOperation``
- ``HistoryOperationHandler``
- ``MainActorHistoryOperationHandler``
- ``HistoryHostLease``
- ``HistorySessionSetup``
- ``HistoryField``
- <doc:RecoveryAndStorage>
