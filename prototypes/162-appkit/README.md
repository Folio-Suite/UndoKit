<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Can a rich editor keep its native Undo stack?

**Recommendation for [#162](https://github.com/Folio-Suite/UndoKit/issues/162) — narrow the proposal.**
Keep the host's text view and responder routing. Use typed Commands for settled edits today,
provided the host already protects its drafts and orders every document operation.
Investigate one smaller integration point inside the shared session before offering a public
AppKit adapter. A second router or an independent draft file alone cannot order work across windows.

This is a disposable experiment on [df49b4d](https://github.com/Folio-Suite/UndoKit/commit/df49b4dc686ec7a8a93880ef17153863eb97116e).
It changes no library, public API, persisted format or release plan.

## What actually happened

The fictional editor starts with **Ra**in. The host gives the letter *i* semantic emphasis
independently of the font. It tracks both as separate attributes. Its deliberately small
ASCII fixture uses UTF-16 offsets. The host commits content and token receipts together
in a scratch file. UndoKit owns the durable group and the Undo/Redo position.

| Action | Live editor and registration | Host and History Session |
| --- | --- | --- |
| Insert `!`, then apply Bold across the four mixed-weight letters | **Rain**! with emphasis still on *i*. Both selector registrations targeted that view's exact text storage on the host's live manager. | Zero writes. An unbound session's `settleEditing()` returned `noChange`. |
| Undo twice, Redo twice | First Undo restored mixed weight. Second restored the original text with only Redo available. Both Redos restored the proposal. All four inverse registrations targeted the storage. | Still zero writes. Returning to the baseline did not end the live transaction. |
| Submit one rich Command and verify authoritative state | Retired known live actions only after acceptance and a matching refresh. | Revision 1. Durable Undo restored the mixed value at revision 2. A fresh lease reopened it and durable Redo restored the rich proposal at revision 3. |
| Undo to the same mixed value again and apply only Bold | Both strings read `Rain`. The rich values differed. The live stack survived refusal. | At revision 4 the host rejected revision 2 even though the base content matched. A fresh submission at the current revision succeeded. |
| Add an unbound `?`, then call session Undo directly | **Rain?** and a live Undo remained on screen. | The call reversed the previous durable group. The host now held **Ra**in. This exercised a direct call as another window could make, without a second physical window. |
| Discard that synthetic conflict, change weight again and close without submitting | The unbound edit was only in the editor. | Reopening restored the earlier mixed value. The session had no draft decision to offer. This was an orderly close. |

### Why the existing string binding cannot carry Bold

As a negative control we enabled rich text on the existing final view and supplied a
`HistoryField<String>`. Live Undo and Redo restored mixed and bold runs correctly.
At commit the mapper received `Rain` twice. Its equality check produced no Commands.
The binding retired the live transaction, the editor stayed fully bold, and the model
remained mixed. This deliberately exceeds the supported plain-text use case.

[Admission](../../UndoKit/Interface/Application/AppKit/NativeHistoryAppKit.swift) covers both
single and multiple ranges. The [observer](../../UndoKit/Modules/NativeEditing/AppKitHistoryObservation.swift)
and [binding](../../UndoKit/Modules/NativeEditing/AppKitHistoryBinding.swift) capture
`editor.string`. Rendering skips equal strings. The
[platform protocol](../../UndoKit/Modules/NativeEditing/HistoryNativeCoordinator.swift),
[field registration](../../UndoKit/Modules/NativeEditing/HistoryFieldRegistration.swift)
and [draft state](../../UndoKit/Modules/NativeEditing/HistoryFieldJournal.swift) also use strings.
Making only the view subclassable would leave these losses in place.

A second control deliberately registered an unrelated callback **on the editor**.
Its captured object was retained until settlement, then released as if it belonged
to text editing. A different target triggered `hostProtocol` and blocked editing.
Identity can identify the target but cannot prove what the callback means. Reserve
a live manager for known text actions. Retain other work for explicit reconciliation.
A host unable to make that separation should decline the integration.

## Three choices

| Choice | Work removed from the host | Framework cost and failure modes |
| --- | --- | --- |
| Host router and settled Commands | Reuses typed delivery, receipts, durable ordering after submission, Undo/Redo and reopening. Removes no live integration work. | No new surface. The host must protect drafts and gate edits, Save, document Undo, semantic Commands and close across all windows. The bypass and lost draft above show the cost of omitting that gate. |
| Adapter for a host view and storage | Could remove per-view manager routing, binding lifecycle, focus handoff and settlement plumbing for conforming editors. | Needs admission before mutation, rich capture and render, coalescing, marked input, selection, storage replacement, scratch routing, target ownership and teardown. Delegate conflicts and misidentified callbacks risk data loss. Untested as an implementation. |
| Smaller shared coordination path | Could remove the host's duplicate reservation, journal, revision checks, settlement and retry logic. The host keeps its manager and responder chain. | Must join the existing queue before a mutation, track the active field and transaction, preserve opaque revisions and reject stale completions. Requires a bounded codec and authoritative refresh. Only the journal component was exercised with rich data. |

[ADR 0007](../../docs/adr/0007-shared-native-history-coordination.md) puts ordering and recovery
in one session per scope. Settled-only use is viable for a host that already owns the whole
pre-submission boundary. It cannot be presented as session-managed native editing.
A parallel queue, automatic adoption of arbitrary callbacks or a second recovery owner would
conflict with that decision. Preserve [ADR 0006](../../docs/adr/0006-uikit-live-and-durable-undo.md)'s
live Redo and composition rules. The host still owns semantics, canonical revisions, persistence,
change counts, selection, presentation, domain validation and authoritative outcome lookup.

**Smallest follow-up, subject to a separate decision.** In a private experiment let one
bounded rich field enter the existing reservation and journal path before mutation.
Use a stable paragraph identity and an immutable base plus revision. Try a second attachment's
Undo and Save during composition, rejection and interrupted delivery. Require one durable
effect on retry, zero older inverses on failed settlement and preservation of unknown callbacks.
Stop if a second queue, document-wide capture or unaudited callback adoption is necessary.
Cross-paragraph edits, attachments, invalidated ranges and merge policy remain open.

## Cost and interruption

A [separate executable](journal/Journal.swift) compiles the unmodified
[package-private journal](../../UndoKitDraftJournals/DraftJournalDirectory.swift).
One process captured an unprepared rich proposal and exited. Another discovered and bound the
same field, then decoded the original mixed run, the bold proposal, semantic emphasis and
revision 42. This exercises storage compatibility between processes. It does not implement a rich
session binding, replay a prepared rich Command, kill a process during a write or test power loss.

For a one-character weight change, each capture encoded both snapshots as JSON, then wrote the
journal atomically. These are logical file bytes and median elapsed times from seven synchronous
captures per size in one optimized process. The clock includes both encodes and the write.
Input construction and view extraction are outside the clock. Fixed sparse styles and ASCII
make this a small synthetic workload. See the [trace](trace.md).

| ASCII text bytes | Proposal bytes | Journal bytes | Median ms |
| ---: | ---: | ---: | ---: |
| 1,024 | 1,063 | 3,165 | 0.292 |
| 65,536 | 65,575 | 175,197 | 1.101 |
| 1,048,576 | 1,048,615 | 2,796,637 | 12.289 |
| 8,388,608 | 8,388,647 | Refused, previous journal unchanged | — |

The [default limit](../../UndoKit/Interface/HistoryTypes.swift) is 8 MiB **per encoded payload**.
The journal's 4× envelope allowance does not lift that check. The one-character change in a
1 MiB field took 11.110 ms in a prior run and 12.289 ms in the clean run. A 1 KiB
paragraph keeps this example near 3 KiB per write regardless of surrounding book size, assuming
the host can read and validate it without scanning the book. This is not a latency guarantee.
Keep the previous evidence and block dependent work on capture failure.

## What the existing bindings establish

These observations apply to the existing text binding and coordinator tests. The rich client
above does not inherit them simply by using the same session.

| Boundary | Observed in existing tests | Still required of an integration |
| --- | --- | --- |
| Marked text | [AppKit coverage](../../Examples/DurableNotes/Tests/DurableNotesCoreTests/NotesAppKitBindingCoverageTests.swift) sets a marked string, refuses immediate commit and settles after replacement. | Admit composition completion while dependent work waits. Never commit a partial conversion. |
| Focus and scratch | The same tests move the first responder between controls, settle on transfer and editing end, and keep an empty scratch stack local. | Use one active field per scope. Keep scratch registrations isolated even when the document has Undo available. |
| Rejection and refresh failure | [Binding tests](../../Examples/DurableNotes/Tests/DurableNotesCoreTests/NotesAppKitBindingTests.swift) keep the rejected draft and stop older Undo. A failed refresh after acceptance blocks editing. Unknown callbacks survive disconnect. | Preserve the draft and callback owner. Reconcile before retirement and never deliver an accepted edit twice. |
| Stale revision and ordering | [Coordinator tests](../../UndoKitTests/HistoryNativeCoordinatorTests.swift) reject equal content with a new revision, order typed work behind a draft and stop dependent work on refusal. | Validate base and revision again at host delivery and keep stale intent out of the queue. |
| Interrupted delivery | [Recovery tests](../../UndoKitTests/HistoryNativeRecoveryTests.swift) reopen after lost reply or failed finalization with the same prepared identity. [Compatibility tests](../../UndoKitTests/HistoryDraftCompatibilityTests.swift) gate incompatible evidence. | Preserve the exact prepared Command. Resolve uncertain delivery from the host receipt before retry or discard. Require an explicit draft decision on reopen. |

**Manual work before any API decision.** Use a real keyboard and Edit menu across two windows,
including Shift-Command-Z, empty scratch focus and rapid focus changes. Exercise actual Japanese
or Chinese input-method selection, cancellation and focus loss during conversion. Check real
font-panel and toolbar actions, paste, replacements spanning paragraphs, selection and change
counts with the host's text storage. Cover the supported floor and current macOS. Offscreen
method calls and explicit groups do not establish responder-chain, event coalescing, accessibility,
third-party storage or physical input behavior.

## Reproduce

From this experiment branch on a Mac with Xcode, run the following command in the repository root.

```sh
prototypes/162-appkit/run.sh
```

The script builds a Swift 6 public client and an isolated journal executable. It uses offscreen
windows, `insertText`, and [AppKit's attribute-change protocol](https://developer.apple.com/documentation/AppKit/NSTextView/shouldChangeText%28in%3AreplacementString%3A%29)
with a nil replacement and `didChangeText()`. AppKit owns the live inverses. The fixture
chooses explicit group boundaries. Its temporary documents and journals are disposable.
Set `PROBE_BUILD` to put the build cache elsewhere.

Tested on arm64 macOS 27.2.1 (26B131), Xcode 27.3 (27C47), Apple Swift 6.4.4.
The repository pins Xcode 27.2 and Swift 6.4.2. These observations are exploratory.
Two runs matched apart from timing. The [interactive walkthrough](walkthrough.html)
is an illustrative model. Open the local file in a browser to try other sequences.

The following filters passed 13 AppKit tests, 51 native coordination and draft tests,
and 11 draft directory tests with no failures. The recorded runs used separate scratch
directories for the two packages.

```sh
build=$(mktemp -d)
swift test --package-path Examples/DurableNotes --scratch-path "$build/Notes" --filter NotesAppKitBinding
swift test --scratch-path "$build/Build" --filter 'HistoryNative|HistoryDraftCompatibility|DraftJournalDirectory'
```
