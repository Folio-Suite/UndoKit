# Connect your own model

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Replace the example's domain host while keeping session and presentation wiring.

The platform guides use `DurableNotesCore` to demonstrate storage and recovery
end to end. Your app supplies its own equivalent of `NoteChange`,
`DurableNotesHost`, and `NotesDocumentLease` using its own datastore.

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

Keep this declaration and its handler for the session lifetime. Obtain the typed
handle with `session.commands(for:)` using the exact registered declaration and
reacquire it after reopening or a History Generation change. Durable Notes hashes
the ordered changes, including each field and its expected and replacement values.
Sorting the JSON keys gives repeatable input
to SHA-256, and the fingerprint stays 32 bytes for any note length. Retries of a
prepared Command must retain its original fingerprint.

Keep compatible readers for retained effects and drafts. Register each family once.
A typed declaration accepts one effect version and codec configuration. Use distinct
family identifiers for incompatible encodings so both readers can remain available.

A typed session checks
the next eligible retained Undo and Redo groups by family, schema version, codec
identifier, and configuration. This check reads their envelopes. Deeper groups
are checked as they become eligible. If a reader is incompatible at open, close
the blocked session and reopen with the matching readers. If an older group
becomes incompatible later, its direction becomes unavailable. For a mixed-family
group the atomic host callbacks own decoding.

## Apply effects and receipts together

Implement ``HistoryOperationHandler`` on an actor, or
``MainActorHistoryOperationHandler`` when the domain belongs on MainActor. Both
provide `apply`, `undo`, `redo` and authoritative `outcome(for:)` lookup.

For each delivered group:

1. Look up its complete token in your durable receipt store. If it already has an
   outcome, return that outcome without applying effects again.
2. Validate **all** members against the current domain state.
3. Prepare the complete ordered effects with `prepareEffects(_:context:)`.
4. Commit the group's complete effect and token-bound receipt atomically in your
   own datastore. Never accept a partial group.
5. Return the prepared outcome unchanged.

Undo and Redo are new deliveries with their own tokens. Their effects and receipts
follow the same atomicity rule. For a mixed-family atomic group, provide the paired
atomic executor and outcome lookup in ``HistorySessionSetup``. Before committing,
ensure the full group's encoded Undo payloads fit `maxPayloadBytes`, and check
the full Redo payloads separately. Include codec envelopes in both totals. A
successful domain write with effects outside the configured bounds leaves history
finalization suspended. Preserve the receipt. Limits are fixed while the store is
open. If the effects fit within the supported ceilings, close all scopes sharing the
store and reopen with sufficient limits so reconciliation can finish.

The sample uses a local writer lock and coordinates each save with other file
coordinator participants. Within one accessor it compares the current file with
its last saved bytes, then atomically replaces the note and receipts together.
A Core Data host can compare its domain revision and commit effects and receipts
in the same domain transaction.

If a write might have succeeded, return `.unresolved` until authoritative lookup
can prove its outcome. The sample reloads the file before answering recovery
lookup. After a restart, a timeout or an absent receipt leaves a possibly
delivered Command unresolved unless other authoritative evidence establishes its outcome.

### Check the actual encoded effects

Call `prepareEffects` on the registered handler inside `apply`, `undo` or `redo`.
Pass the supplied context and one effect per member in delivery order. The
following helper assumes you have checked for prior receipts, validated the
group and staged the new state without writing it. Its synchronous commit
closure saves that state and the complete token-bound evidence together.

```swift
extension HistoryOperationHandler {
    func commitChanges(
        _ proposed: [HistoryTypedEffect<Effect>],
        context: HistoryOperationContext,
        save: (HistoryToken, [HistoryTypedEffect<Effect>]) throws -> Void
    ) -> HistoryTypedOutcome<Effect> {
        let prepared: HistoryPreparedEffects<Effect>
        do {
            prepared = try prepareEffects(proposed, context: context)
        } catch {
            return .rejected
        }
        do {
            try save(context.token, proposed)
            return prepared.outcome
        } catch {
            return .unresolved
        }
    }
}
```

The `undoBytes` and `redoBytes` totals include the actual encoded envelopes.
Preparation also checks member order, identity and resource limits. It
reserves no disk space. The host still secures resources, supplies stable
evidence on restart and handles failed finalization. Keep the staged values
unchanged through commit. The prepared outcome reuses the checked bytes.
Rebuilding an accepted outcome from raw values invokes the codec again.

### Read a typed historical member

Keep the session open and the plan active. Use the same registered handler
and the step's actual ordinal. Read ascending ordinals for a forward plan
and descending ones for a reverse plan. This helper reads one note effect.

```swift
func previewNoteMember<Handler: HistoryOperationHandler>(
    _ handler: Handler, reader: HistorySessionAdvanced, plan: HistoryRecoveryPlan,
    step: HistoryRecoveryStep, ordinal: Int
) async throws -> HistoryRecoveryEffect<NoteChange> where Handler.Effect == NoteChange {
    try await handler.recoveryEffect(plan, groupID: step.groupID, ordinal: ordinal, from: reader)
}
```

The result keeps the original member ID and ordinal. Apply its `effect` to an
isolated preview. Release the plan on every exit. Use a handler method to
consume a non-Sendable effect on its actor. A main-actor handler can perform
the same read synchronously on the main actor. No live operation runs.

## Give the session a domain lease

A ``HistoryHostLease`` acquires and releases only your domain resources. Its
initializer must not acquire them: the application collection retains ownership
**before** calling `open`. Use the asynchronous configure closure when operation
setup needs the opened host, as shown in <doc:FirstUndoGroup>.

The returned ``HistorySessionSetup`` names the history URL, stable scope and
working identity and registered operations. Share the document wrapper across
presentations. Reuse the same lease when reopening an already live document.

During closure, UndoKit releases history resources before calling the lease’s
`close()`. It checks for newly arrived native registrations again after that call.
If closure is blocked, the owner stays available for recovery even if the domain
resources have already been released.

When a document and its history can sync independently, supply `acceptedTokens`
in the setup. Verify the document's active generation and return its accepted
receipts for that scope. UndoKit compares their identities with finalized and
pending history before recovery. This opt-in check reads receipt identities
once per scope opening, including accepted Commands that were pruned or ran
with recording off. Hosts that discard those receipts need another way to
establish that they opened a matching pair.

## Stage a synchronous document save

When the document system supplies a temporary package directory only inside
a synchronous writer, await ``HistorySession/settleEditing()`` beforehand.
Proceed after acceptance or no change. Handle an unresolved outcome or draft
decision first. Keep the document under exclusive coordination during the write.

```swift
@MainActor func stageDocument(
    _ session: HistorySession, in package: URL,
    writeDocumentReceiptsAndResources: (URL) throws -> Void
) throws {
    let history = package.appendingPathComponent("History.sqlite")
    try session.advanced.withSynchronousCoordinatedCopy(to: history) { destination in
        try writeDocumentReceiptsAndResources(destination.deletingLastPathComponent())
    }
}
```

The writer stages current host content for every scope. UndoKit refuses new
mutations and writes the closed history file last. Publish the package only
after successful return. Discard the entire staging package on error.
The callback and database copy run on the main actor. For a large package
or a host on another actor, prefer preparing the copy earlier with
``HistorySessionAdvanced/withCoordinatedCopy(to:capture:)`` and validating
the captured document revision at publication.

## Map native fields

A ``HistoryField`` declares a stable field ID and mapping ID, codec, typed handle,
authoritative value/revision read and a mapping from the base snapshot plus
proposed value to Commands. Return an empty array for a known no-op. Equal visible
values are not enough to establish that the authoritative revision is unchanged.

The sample uses its application counter as the revision because all its accepted
changes pass through one writer. Use your domain's real revision scheme when
other writers or external edits are possible. Bind this field through the native
platform adapters; they handle draft capture, settlement and refresh.

## Keep your own editor on the application API

Suppose your app owns a rich-text view. It can keep the responder chain, selection,
formatting and live Undo actions while one shared ``HistorySession`` coordinates the
document. Bind one stable field per attachment. A view can display just one paragraph
taken from an indexed document. Use immutable snapshots whose equality includes
formatting and semantic attributes.

This example connects a host’s capture and display functions. The caller keeps the
attachment, binding, editor and a private stack together for the presentation’s lifetime.

```swift
@MainActor func bindParagraph<Value>(
    _ field: HistoryField<Value>, to attachment: HistoryAttachment,
    live: UndoManager,
    snapshot: @escaping @MainActor () -> (value: Value, composing: Bool),
    display: @escaping @MainActor (Value) -> Void
) async throws -> HistoryFieldBinding<Value> {
    try await attachment.bindField(
        field, liveUndoManager: live, capture: snapshot, render: display,
        retireLiveEdits: { live.removeAllActions() })
}

@MainActor func editParagraph<Value>(
    _ binding: HistoryFieldBinding<Value>, change: @MainActor () -> Void
) -> Bool {
    binding.performEdit(change)
}
```

Bind only while the attachment is available. A render may run before
installation finishes. Wait for the returned binding before admitting
edits and handle cancellation even if the initial value is already visible.

Use a dedicated live manager containing **only** actions you created for this field.
Never pass the document manager or a stack shared with unrelated edits. Route
document requests through the attachment. Keep unexplained registrations there
until the host has reviewed them and can explicitly reconcile them.

Wrap each synchronous mutation, including a live Undo or Redo, in
``HistoryFieldBinding/performEdit(_:)``. A refusal leaves the closure uncalled.
Finish marked text through the same binding even if another window is waiting.
Check the attachment’s status for journal failure after a change. A restored
draft needs an explicit retry or discard. Disconnect before releasing the editor.
Rendering a refresh must not trigger another edit.

Check paste and replacement sizes **before** materializing a large value.
Bound the live stack too. The field codec and session payload limits protect
encoded recovery evidence after extraction. Capturing a short paragraph from
a full-document scan still pays for the scan.

## Keep ordinary call sites small

A rename button submits a typed rename through its current ``HistoryCommands``.
The operation declaration and session handle encoding and admission. For advanced
work on an existing document, use ``HistorySession/advanced``. Integrate directly
with ``HistoryStore`` and ``HistoryEngine`` when the app owns the lower-level
session lifecycle itself.

## Source to study

- [Domain model and Commands](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/Note.swift)
- [Atomic host and receipts](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/DurableNotesHost.swift)
- [Lease, operation registration and field mapping](https://github.com/Folio-Suite/UndoKit/blob/main/Examples/DurableNotes/Sources/DurableNotesCore/NotesDocumentLease.swift)

## Topics

### Register and deliver operations

- ``HistoryOperation``
- ``HistoryOperationHandler``
- ``MainActorHistoryOperationHandler``
- ``HistoryCodec``

### Connect the domain to a document

- ``HistoryHostLease``
- ``HistorySessionSetup``
- ``HistoryField``

### Recover after an interruption

- <doc:RecoveryAndStorage>
