# Your first Undo Group

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Open a document, submit a typed edit, then Undo, Redo and reopen it.

## Run something first

Clone the repository, select the latest production Xcode, and run the example from the repository root.

```sh
ruby scripts/run-durable-notes.rb --launch
```

In **Document A**, choose **Apply grouped example**. Its title becomes `Shopping`
and its body becomes `Tea and bread`. Undo restores the original title and body
together. Redo reapplies both changes. Type into the body and try native Undo
and Redo to step through the live typing history. **Commit typing** settles that draft into a durable Undo Group.

There are also [UIKit](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/UIKit),
[SwiftUI Mac](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUIApp)
and [SwiftUI iPhone/iPad](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUI)
apps. Their READMEs give launch commands and interactive exercises.

## Open one shared document session

The following snippets use `NotesDocumentLease` and `NoteChange` from the sample's
`DurableNotesCore` product. The sample app owns both types.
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

Pass `.create` for a new document and `.existing` for a known one. Use the same
mode for the lease and session configuration. To register a new History Scope
in an existing store, set the store mode to `.existing` and `scopeMode` to `.create`.
Mixed-family groups require both `atomicGroupExecutor` and `atomicOutcomeLookup`
in the session setup.

Open this wrapper **once per document**, then share it between presentations. Each
presentation gets its own attachment. The complete sample registry deduplicates
requests for the same document. ``HistorySessions`` retains the owner even when
opening blocks, so recovery and closure stay with that owner.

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
both values on the same typed handle. The host accepts the complete ordered group
atomically. Keep the handle for the session's current History Generation. Reopen
or retire that generation and you must obtain a new handle for the exact registered
operation before submitting again.

## Respond to the submission result

| Result | What your UI should do |
| --- | --- |
| `.accepted` | Show the accepted state and check session readiness before enabling input. |
| `.noChange` | Refresh controls quietly after an empty inverse, empty settlement or local draft discard. |
| `.rejected` | Explain that the host declined the request without accepting a change. |
| `.unexecuted` | The request did not reach delivery. After resolving its cause, let the user submit fresh intent. |
| `.failed` | A usable failure was established. Inspect the failure and current status. |
| `.unresolved` | Keep recovery visible and editing blocked while reconciling the original request. |

The helper returns `nil` when the title already matches. That check happens
before submission, so the local no-op never enters UndoKit.

## Undo, Redo and close

You can await `document.history.undo()` and `redo()` for application controls, or
supply a presentation attachment's UndoManager to native menus and responders.
The platform guides show the latter. Native live typing and settled application
history share that route without persisting each keystroke.

At the **document** ownership boundary, await `document.history.close()` and check
that its phase is `.closed`. If closure is blocked, keep the session, resolve the
reported issue and retry closure. The host lease may already have closed.
Closing one window of a shared document only disconnects that window's attachment.

Reopen with `.existing`, read the host's state and receipts, and check Undo/Redo
availability in ``HistorySessionStatus``. Reopening reconciles already delivered
work from authoritative outcomes. Present a deliberate retry or discard choice for
recovered field drafts.

## Moving a beta host to 1.0

Add `.noChange` to exhaustive switches over both `HistorySubmissionResult` and
`HistoryResult`. An unavailable inverse, settlement without work and local
draft discard require no host refusal message. Keep handling `.rejected` for
an authoritative refusal, including one returned again for the same Command.

After migrating a beta store, verify both retained Undo and Redo readers. See
<doc:HostingYourModel> for the codec checks and the per-direction effect budget.
An older group can exceed the current 64 MiB Command ceiling in one direction.
The group stays intact and that inverse stays unavailable. Where its material is
available, use host reconstruction as described in <doc:RetainedHistoryAndResources>.

The framework's generated Core Data aliases are private in 1.0. Code that used
those aliases directly can import Foundation's `NSSet` or Core Data's
`NSManagedObject` as appropriate. See <doc:PreviewCompatibilityAndSupport> for
the supported store upgrade.

## See Also

### Connect the user interface

- <doc:AppKitIntegration>
- <doc:UIKitIntegration>
- <doc:SwiftUIIntegration>

### Integrate and recover your data

- <doc:HostingYourModel>
- <doc:RecoveryAndStorage>
- <doc:RetainedHistoryAndResources>
