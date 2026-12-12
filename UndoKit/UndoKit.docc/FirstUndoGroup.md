# Your first Undo Group

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Open a document, submit a typed edit, then Undo, Redo and reopen it.

## Run something first

Clone the repository, select Xcode 27.1 (27A9275), and run an example from its root:

```sh
ruby scripts/run-durable-notes.rb --launch
```

In **Document A**, choose **Apply grouped example**. Its title becomes `Shopping`
and its body becomes `Tea and bread`. Undo restores both fields together; Redo
restores both. Type into the body: native Undo/Redo now walks the live typing
history. **Commit typing** settles that draft into a durable Undo Group.

There are also [UIKit](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/UIKit),
[SwiftUI Mac](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUIApp)
and [SwiftUI iPhone/iPad](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUI)
apps. Their READMEs give launch commands and interactive exercises.

## Open one shared document session

The following snippets use `NotesDocumentLease` and `NoteChange` from the sample's
`DurableNotesCore` product. **Those are app-owned example types, not UndoKit API.**
The lease opens `Note.json`, retains its writer lock, and registers a typed change
handler. UndoKit owns the separate history database and draft journal.

Keep a ``HistorySessions`` collection in your app owner. Pass that same collection
when opening documents, and keep the returned document owner outside transient
views. This small wrapper is shared by the three platform guides:

```swift
import Foundation
import DurableNotesCore
import UndoKit

@MainActor final class NoteDocument {
    let history: HistorySession
    let lease: NotesDocumentLease
    let changes: HistoryCommands<NoteChange>

    private init(history: HistorySession, lease: NotesDocumentLease) throws {
        self.history = history
        self.lease = lease
        changes = try lease.commands(in: history)
    }

    static func open(
        at directory: URL, mode: HistoryOpenMode, in sessions: HistorySessions
    ) async throws -> NoteDocument {
        let lease = NotesDocumentLease(directory: directory)
        let history = await sessions.open(
            documentURL: directory, mode: mode, lease: lease
        ) {
            try await lease.setup(mode: mode)
        }
        guard history.status.phase == .ready else {
            throw history.status.issue ?? HistoryFailure(
                .storage, stage: .admission, disposition: .suspended)
        }
        return try NoteDocument(history: history, lease: lease)
    }
}
```

Use `.create` only for a deliberately new document, `.existing` when reopening a
known one. Persist the document's scope and working identity; never generate new
identities each launch to get around an opening failure. The sample stores them
in its domain file. A partial or missing known document is an error, not a reason
to create replacement history.

Pass the same opening mode to the lease and session configuration. To register
a new History Scope in an existing store, use `.existing` for the store mode
and set `scopeMode: .create` explicitly. Mixed-family groups require both
`atomicGroupExecutor` and `atomicOutcomeLookup` in the session setup.

Open this wrapper **once per document**, then share it between presentations.
The lease and operation declaration have stable identity while open. The complete
sample registry also deduplicates requests for the same document and handles
blocked acquisition; use that pattern for a multiwindow app. A blocked session
remains retained by the application collection so recovery can finish.

## Localize durable native action names

Operation metadata is opaque to UndoKit. The Durable Notes operation records the
`durable-notes.action` family and one of `title`, `body` or `note`. The host can
decode that payload and install a resolver on the main actor:

```swift
@MainActor
func installActionNames(on document: NoteDocument) {
    document.history.setNativeActionNameResolver { payload in
        guard payload.family == "durable-notes.action",
              let name = String(data: payload.data, encoding: .utf8)
        else { return nil }
        switch name {
        case "title":
            return NSLocalizedString(
                "Change Title",
                comment: "Native action name, without Undo/Redo prefix")
        case "body":
            return NSLocalizedString(
                "Edit Note Body",
                comment: "Native action name, without Undo/Redo prefix")
        case "note":
            return NSLocalizedString(
                "Change Note",
                comment: "Native action name, without Undo/Redo prefix")
        default: return nil
        }
    }
}
```

Missing metadata, an unknown key, a nil result or a thrown resolver error leaves
the native generic label in place. Install the resolver again after reopening and
after a language change so names reflect the current localization. Keep the
synchronous resolver short, avoid session mutation, and capture host owners weakly.
Add translations for these source strings in your app's own localization bundle;
without translations, the example still displays readable action names.
Focused live/local typing keeps its own native names. Native Undo/Redo starts
asynchronous semantic work; use `waitForNativeOperations()` when the caller must
observe its completion.

## Submit application intent

Here is a rename button's action. Read the current title, filter a known no-op,
and submit a typed value. The example handler validates the expected title before
accepting it, so a stale read cannot overwrite a concurrent accepted edit.

```swift
@MainActor
func renameNote(_ document: NoteDocument, to title: String) async throws
    -> HistorySubmissionResult? {
    let oldTitle = try await document.lease.read().note.title
    guard oldTitle != title else { return nil }
    return await document.changes.submit(
        NoteChange(field: .title, expected: oldTitle, replacement: title))
}
```

For title and body changes that must succeed together, call `submitGroup` with
both values on the same typed handle. One host callback accepts the complete
ordered group atomically. Your editing call sites do not assign transaction
identities, encode payloads or take whole-document snapshots.

| Result | What your UI should do |
| --- | --- |
| `.accepted` | Show the accepted state; also check session readiness before enabling input. |
| `.noChange` | Refresh controls quietly after an empty inverse, empty settlement or local draft discard. |
| `.rejected` | Explain that validation declined the request; no semantic effect was accepted. |
| `.unexecuted` | The request did not reach delivery. After resolving its cause, let the user submit fresh intent. |
| `.failed` | A usable failure was established. Inspect the failure and current status. |
| `.unresolved` | Keep recovery visible and editing blocked; reconcile the original request. |

The helper returns `nil` for its local no-op; that request never enters UndoKit.

## Undo, Redo and close

You can await `document.history.undo()` and `redo()` for application controls, or
supply a presentation attachment's UndoManager to native menus and responders.
The platform guides show the latter. Native live typing and settled application
history share that route without persisting each keystroke.

At the **document** ownership boundary, await `document.history.close()` and check
that its phase is `.closed`. A blocked close retains recovery ownership; do not
release or replace the domain resources prematurely. Closing one window of a
shared document only disconnects that window's attachment.

Reopen with `.existing`, read the host's state and receipts, and check Undo/Redo
availability. Reopening reconciles authoritative outcomes; it does not redeliver
accepted changes. Recovered field drafts require a deliberate retry/discard choice.

## Next

- <doc:AppKitIntegration>
- <doc:UIKitIntegration>
- <doc:SwiftUIIntegration>
- <doc:HostingYourModel>
- <doc:RecoveryAndStorage>

## Moving a beta host to 1.0

Add `.noChange` to exhaustive switches over both `HistorySubmissionResult` and
`HistoryResult`. An unavailable inverse, settlement without work and local
draft discard require no host refusal message. Keep handling `.rejected` for
an authoritative refusal, including one returned again for the same Command.

Before accepting a group, sum the encoded Undo bytes across members and
separately sum the Redo bytes. Each total must fit `maxPayloadBytes`.
Include codec envelope overhead. A receipt outside these bounds suspends
finalization. Keep the receipt and reopen with sufficient limits before
reconciling. Existing groups are never split to fit a smaller budget.
A beta group can exceed the 64 MiB Command ceiling in one direction.
Its History remains intact, but that direction stays unavailable even at
the maximum setting. Preserve the original and use host reconstruction
when the necessary material is available.

When reopening typed sessions, register the readers for both available
directions. UndoKit checks the family, version, codec identifier and
configuration of the next retained Undo and Redo groups. It does not run
host decoders or scan the entire stack. When an edit or reconciliation
exposes an older group, an incompatible reader disables that direction.
An explicit attempt returns an unexecuted compatibility failure. For mixed groups the host owns
decoding through the paired atomic callbacks. Keep readers for deeper
groups, drafts and pending outcomes. Use distinct family identifiers for
incompatible encodings and ensure only the authoritative handler answers
each receipt lookup. If opening reports a compatibility issue, close the
blocked session and reopen with the original readers. Preserve the paired
document and History.

The generated Core Data aliases are no longer exported. If you used one
directly, use Foundation's `NSSet` or Core Data's `NSManagedObject` as
appropriate. Ordinary typed operations need no replacement.
