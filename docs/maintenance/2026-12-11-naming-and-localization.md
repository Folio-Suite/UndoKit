<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Public names, localization and Undo/Redo Availability

[Issue #108](https://github.com/Folio-Suite/UndoKit/issues/108) ·
[Issue #84](https://github.com/Folio-Suite/UndoKit/issues/84) ·
2026-12-11 · `498e18e`

Document the current routes before changing their names. Keep native menu and
toolbar validation tied to the `UndoManager` that will receive the action.
UndoKit currently exposes engine eligibility and combined session status.
An explicit document Undo with a draft also depends on host acceptance at
settlement. [Within Durable Notes](../../Examples/DurableNotes/README.md#live-editor-and-document-undoredo),
the live Redo at baseline and persisted Redo after reopen make those distinctions
observable to a consumer.

## Terminology and caller cost

Use the terms in [CONTEXT.md](../../CONTEXT.md). The live editing distinction
follows [ADR 0006](../adr/0006-uikit-live-and-durable-undo.md). Shared session
ownership follows [ADR 0007](../adr/0007-shared-native-history-coordination.md).

| Current public surface | Reading and tradeoff |
| --- | --- |
| [`HistorySessions`, `HistorySession`, `HistorySessionConfiguration.scope`, `HistoryAttachment`](../../UndoKit/Interface/Application) | A History Scope is a stable identity, a History Session is its live owner, and an attachment connects one presentation. Keep these distinctions. `scope` is an identifier (`UUID`). A future `scopeID` spelling would clarify that at the cost of changing property, initializer and wrapper references. A new identity type would also affect host serialization and bridges. |
| [`HistoryOperation`, `HistoryCommands`, `HistoryCommand`, `HistoryMember`, `HistoryEffect`](../../UndoKit/Interface/HistoryTypes.swift) | A `HistoryOperation<C>` registers a typed operation family. `commands(for:)` gives the caller a `HistoryCommands<C>` handle for submitting intent. `HistoryCommand` is the identified request, and its ordered `HistoryMember` values describe the requested atomic work. The host returns effects upon acceptance. Reserve Action for the accepted change. Renaming `HistoryCommands` to emphasize its handle role would mainly affect explicit types and wrappers, with little gain at inferred call sites. See the [registration](../../UndoKit/Interface/Hosting/HistoryOperation.swift) and [handle methods](../../UndoKit/Interface/Application/HistoryCommands.swift). |
| [`HistoryHostOutcome`, `HistoryReceipt`, `HistoryResult`, `HistorySubmissionResult`](../../UndoKit/Interface/HistoryTypes.swift) | An accepted or rejected host outcome establishes semantic effect or no effect. A successful caller receipt establishes finalization. Keep `.noChange` for empty inverse or local draft handling, `.rejected` for authoritative host refusal, and `.unexecuted` for a request stopped before delivery. A prerequisite can require recovery even when the dependent request is `.unexecuted`. A case rename changes exhaustive switches, including hosts that map recovery UI. The application result already implements the `.noChange` distinction proposed in [#79](2026-12-11-public-surface-review.md). See [result mapping](../../UndoKit/Interface/Application/HistorySessionTypes.swift) and [native prerequisites](../../UndoKit/Modules/Transactions/HistoryAdmittedExecution.swift). |
| [`HistoryEntry`, `HistoryEntryKind`, `historyPage`, `HistoryReadIdentity`](../../UndoKit/Interface/Advanced/RetainedHistory/HistoryReading.swift) | One entry describes an accepted Undo Group and counts constituent Actions. The `.command`, `.undo` and `.redo` cases describe the group's role. Check Undo/Redo Availability separately from the retained chronology identified by `HistoryReadIdentity.latestGroupID` and `.latestAcceptedSequence`. A group-specific name could clarify query results and would change browser models and API signatures. Keep the existing spelling and clarify the docs first. |
| [`HistoryCheckpoint`, `HistoryRecoveryPlan`, `HistoryRetentionHold`, `HistoryObjectReference`](../../UndoKit/Interface) | Keep Checkpoint, Recovery Plan and Retention Hold as distinct concepts. A Checkpoint points to a Historical State, a plan describes required reconstruction material, and a hold protects designated material from pruning. `HistoryObjectReference` represents a Retained Object Reference in a host-owned Retention Store. Prefer elaborating that relationship in API documentation to renaming the type used in host resource callbacks. See [retained History and resources](../../UndoKit/UndoKit.docc/RetainedHistoryAndResources.md). |
| [`HistorySnapshot`, `HistorySessionStatus`, `hasLiveTransaction`, `permitsEditing`](../../UndoKit/Interface/Application) | `snapshot` is the transaction view. `status` adds session phase, a draft recovery decision and combined Undo/Redo flags. `hasLiveTransaction` identifies a participating presentation. Platform `permitsEditing` includes its presentation availability. Renaming `snapshot` could clarify its level, but a name such as `durableSnapshot` would imply survival after reopen even under Recording Off. Leave existing flags in place while deciding how to expose readiness for an explicit document command. |
| [`nativeHistoryUndoManager`, `requestCommit()`, `commit()`, `undoDocument()`, `redoDocument()`](../../UndoKit/Interface/Application/SwiftUI) | The environment manager is a focus-aware facade on a bound presentation. `requestCommit()` reports the immediate request decision. Await `commit()` for settlement outcome or `undoDocument()`/`redoDocument()` for settlement followed by attempted inversion. The AppKit binding's `settleEditing() -> Bool` is another spelling of a request. The session's asynchronous `settleEditing()` returns the outcome. If a future minor release removes the AppKit alias, replace its Boolean uses with `requestCommit()` and its outcome-seeking uses with `await commit()` and handle the result. See [AppKit](../../UndoKit/Modules/NativeEditing/AppKitHistoryBinding.swift) and [UIKit](../../UndoKit/Modules/NativeEditing/UIKitHistoryBinding.swift). |

## Which availability answers the caller's question

| Caller intent | Current observation | Limit |
| --- | --- | --- |
| Enable a native editor action or a focus-aware Edit menu or toolbar action. | Read the invoked editor or presentation `UndoManager` flags and name. Refresh when focus and native availability change. UIKit and AppKit can select the live stack, local scratch or the session facade. | The live stack can run out while the engine still has an eligible group. During marked text a bound native route can be disabled while the session exposes live flags. See the [UIKit routing](../../UndoKit/Modules/NativeEditing/UIKitHistoryRouting.swift) and [AppKit selection](../../UndoKit/Modules/NativeEditing/AppKitHistoryBinding.swift). |
| Show the eligible transaction-level group at the current Undo/Redo Position. | Read `session.snapshot.canUndo` and `.canRedo` alongside `session.status` for readiness and draft recovery. | The snapshot can include transient position groups under Recording Off. An eligible group can still encounter admission, host or finalization failure. History retained for browsing can outlive eligibility. See [eligibility](../../UndoKit/Modules/Transactions/HistoryAvailability.swift) and [position policy](../../UndoKit/Modules/Transactions/HistoryPositionPolicy.swift). |
| Offer an explicit document action that settles the draft first. | Observe session readiness and draft decisions. Invoke `await session.undo()`/`redo()` or the equivalent document binding method and handle its result. | A newly accepted draft can create an Undo step from an empty position or end an existing Redo path. A baseline live Redo can set `status.canRedo` when document Redo would find no eligible group. Refusal or uncertainty stops the dependent inverse. Platform binding methods also check presentation availability and marked text before forwarding the request. See [status construction](../../UndoKit/Modules/Sessions/HistorySessionPresentation.swift) and [admitted execution](../../UndoKit/Modules/Transactions/HistoryAdmittedExecution.swift). |

Keep the focus-aware flags for their existing callers. If consumers need
separate document controls, first decide whether enabling the control means
an invocation can be attempted or an inverse is already eligible. An attempt
signal can represent pending settlement without predicting acceptance. An
eligibility signal can describe the pre-settlement position but may disable
an otherwise useful draft Undo. A Boolean that promises post-settlement
success would require foreknowledge of the authoritative host outcome.
Review Undo and Redo separately. Before changing existing flags, cover an
empty engine with active draft Undo, baseline live Redo, a draft that retires
durable Redo, focused scratch, multiple attachments, marked text, refusal,
suspension, reopen, and transient Undo under Recording Off. Include whether
consumers observing status or manager notifications need to change callbacks.

## Localization ownership

| Owner | Strings and treatment |
| --- | --- |
| UndoKit | Localize the framework-supplied duplicate and missing-editor messages in both SwiftUI containers. AppKit sets an explicit duplicate-editor accessibility label and currently changes only the visible text for a missing editor. Give each state matching visible and spoken copy. UIKit exposes the diagnostic label text and a stable accessibility identifier. Test both states and promotion of a waiting presentation in both package and native builds after adding resources. [AppKit container](../../UndoKit/Interface/Application/SwiftUI/NativeHistorySwiftUIAppKit.swift) · [UIKit container](../../UndoKit/Interface/Application/SwiftUI/NativeHistorySwiftUI.swift) |
| Platform and native editor | Foundation supplies generic menu titles and formats the resolved action phrase into a full menu title. Native editors supply the action names for their own live operations. A host that draws its own Undo/Redo controls owns their displayed titles and accessibility copy. [Native name tests](../../UndoKitTests/HistorySessionActionNameTests.swift) · [SwiftUI sample toolbar](../../Examples/DurableNotes/SwiftUI/Sources/SwiftUINotesScene.swift) |
| Host | Resolve stable `HistoryOperationMetadata.presentation` keys at display time with `setNativeActionNameResolver(_:)`. Reinstall the resolver after reopen or a language change. Return nil for unknown data to get generic native phrasing. Localize host-generated labels, status, recovery guidance and Checkpoint defaults. Preserve user-authored note text and Checkpoint names. Keep family, codec, mapping, resource and automation identifiers stable. [Resolver contract](../../UndoKit/Interface/Application/HistorySession.swift) · [Durable Notes metadata](../../Examples/DurableNotes/Sources/DurableNotesCore/NotesDocumentLease.swift) |
| Sample apps | Replace displayed raw scene/session phases and error descriptions with strings selected from `HistoryFailure.cause`, `.stage` and `.disposition`, with recovery wording suited to that sample flow. Offer the explicit upgrade choice for `.migrationRequired`. Use diagnostic descriptions in logs with appropriate privacy handling. Decouple automation identifiers from translated control titles, including the UIKit sample's current title-based binding of identifiers. [UIKit controls](../../Examples/DurableNotes/UIKit/Sources/NotesUIKitController.swift) · [AppKit alert](../../Examples/DurableNotes/Sources/DurableNotesApp/main.swift) · [Failure contract](../../UndoKit/Interface/HistoryFailure.swift) |

The framework copy can be fixed without an API rename. Validate resource lookup
in each distribution and validate VoiceOver for missing and duplicate-editor
states. Keep the stored metadata keys stable so that presentation works after
language changes, reopen and upgrade. Keep diagnostic failure fields structured
so hosts can map them to their own language and authority to recover.

## Continuity and regression evidence

The maintainer chose to keep the names and availability contracts in the
merged C1 API, subject to symbol and consumer verification at #84.
The examples distinguish focused commands from transaction eligibility.
Framework localization and accessibility copy fixes remain separate work.
No caller or store migration is required. Preserve the [supported 0.2.0 route](../history-compatibility.md#migration-and-continuity-promises)
for any follow-up. A host receiving `.migrationRequired` can close the writer,
coordinate the matched files, and explicitly migrate to a fresh destination with
the stable working identity. Preserve host payload readers, receipts, required
resources, and the original archive through receipt-aware reopen and the
durable URL switch. Source renames belong in release notes for a breaking release, with before-and-after calls and any changes to callbacks or results.
Presentation changes should preserve stored keys, identity, eligibility and
recovery semantics unless a separately reviewed behavioral change requires
otherwise.

- [HistorySessionActionNameTests](../../UndoKitTests/HistorySessionActionNameTests.swift)
  asserts name selection after Undo/Redo and reopen, availability under resolver
  changes and failures, and hidden names during pending and suspended work.
- [NotesAppKitBindingTests](../../Examples/DurableNotes/Tests/DurableNotesCoreTests/NotesAppKitBindingTests.swift)
  asserts local Redo at baseline with zero host applications or receipts and
  preserves live work after a rejected prerequisite. The [installed AppKit
  checks](../../Examples/DurableNotes/Sources/DurableNotesApp/NativeChecks.swift)
  also assert explicit commitment, focused native names, scratch routing, and
  durable availability on reopen. The [UIKit checks](../../Examples/DurableNotes/UIKit/Sources/UIKitChecks.swift)
  exercise corresponding control and toolbar routes.
- [HistoryRecordingTests](../../UndoKitTests/HistoryRecordingTests.swift)
  exercises transient session eligibility and retained Checkpoints under
  Recording Off. [HistoryMigrationTests](../../UndoKitTests/HistoryMigrationTests.swift)
  uses published-writer histories to assert receipt preservation, grouped Undo/Redo,
  and recovery without redelivery. [Fixture provenance](../../scripts/migration/README.md)
  describes the original reader and writer.

Run the package and installed consumer checks with the selected toolchain.
Use both Debug and Release before shipping a behavioral or resource change.

```sh
ruby scripts/check-toolchain.rb
scripts/test-package.sh --filter 'History(SessionActionName|NativeCoordinator|Recording|Migration)Tests'
scripts/test-package.sh -c release --filter 'History(SessionActionName|NativeCoordinator|Recording|Migration)Tests'
ruby scripts/run-durable-notes.rb --check
ruby scripts/run-durable-notes-swiftui-macos.rb --check
ruby scripts/run-durable-notes-uikit.rb
ruby scripts/run-durable-notes-swiftui-ios.rb
```

On Xcode 27.2 the Debug and Release package suites passed, including the
action name, recording and migration checks. Portable and installed AppKit
checks also passed in both configurations. The UIKit and SwiftUI commands
above are follow-up checks. A source audit and method-driven
tests cannot qualify translations or spoken output. Retain separate evidence
for a translated locale, locale change across reopen, and VoiceOver. The
historical [native observations](../diagnostics/2026-10-18-real-native-observations.md)
retain their original revisions and runtime limits. Simulator checks cannot
establish physical keyboard, human IME, or supported OS floor behavior.
