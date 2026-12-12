<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Public surface review after HistoryV2

[UndoKit #79](https://github.com/Folio-Suite/UndoKit/issues/79) · 2026-12-11 ·
`e69715a84b0cbedaa3dc8d736034a49d4602eb30`

The typed session path keeps editors small. All five concerns from the
`1914677` review still reproduce after the storage change. Two additional
questions concern sharing a live session. This review changes no behavior.

## What a host does

1. Keep one [HistorySessions](../../UndoKit/Interface/Application/HistorySessions.swift)
   on the main actor. Open with a resource-free lease, then build the setup
   from the acquired document's stable working identity, scope and registered
   operations. Check `session.status` before enabling edits. Attach each window
   to the same owner. Use `session.advanced` for retained History and lifecycle
   controls. A direct `HistoryStore` and `HistoryEngine` integration owns its
   own scopes under [ADR 0007](../adr/0007-shared-native-history-coordination.md).
2. Obtain `let edits = try session.commands(for: rename)` once. Filter semantic
   no-ops before `await edits.submit(change)`. A `submitGroup` delivers all
   members atomically. The host commits the effect and token-bound receipt
   together. A [Command](../../CONTEXT.md) requests change. Acceptance
   establishes Actions and one Undo Group. A History Scope survives the end
   of its History Session. A generation change retires old handles.
3. Use the binding's `undoManager` for live typing. Explicit `await session.undo()`
   settles the draft before reversing a group. Refusal or uncertainty stops
   the dependent request. Preserve marked text. Redo applies the next eligible
   group, and a newly accepted edit can end that path. Neither live typing
   steps nor retained History alone imply document availability
   ([ADR 0006](../adr/0006-uikit-live-and-durable-undo.md)).
4. Disconnect the departing window. At document closure await `session.close()`
   and verify `.closed`. Keep blocked owners for recovery. Reopen with
   `.existing`, original identities, readers, resources and receipts. Reacquire
   handles, reinstall display resolution and bind any recovered fields before
   choosing `retryDraft()` or `discardDraft()`.
5. Switch on [HistorySubmissionResult](../../UndoKit/Interface/Application/HistorySessionTypes.swift).
   Reflect `.accepted` from authoritative state. A real `.rejected` proves
   no semantic effect. Resubmit `.unexecuted` only as fresh intent when ready.
   Inspect the cause of a usable `.failed`. For `.unresolved`, preserve evidence
   and call `reconcile()` for lookup without replay. Check stage, disposition
   and status even when reconciliation returns nil. Suspension blocks edits.
   A reset requires explicit adoption of coherent state.

The Swift labels `commands(for:)`, `submitGroup(_:)` and `outcome(for:)`
express lookup, mutation and evidence clearly. The AppKit binding's synchronous
`settleEditing() -> Bool` reports a request, while the session's asynchronous
method returns an outcome. Both bindings already offer `requestCommit()` and
`await commit()` for that distinction.

[Typed handlers](../../UndoKit/Interface/Hosting/HistoryTypedHosting.swift)
run on their actor or the main actor. [Submission](../../UndoKit/Interface/Application/HistorySession.swift)
reserves FIFO admission and captures intent before asynchronous encoding.
Freeze mutable references in `capture` even for `Sendable` Commands. For
actor-local values use [HistoryLocalOperation](../../UndoKit/Interface/Advanced/HistoryLocalCommands.swift).
Avoid awaiting reentry from a host callback. Cancellation can remove queued
work, while possible delivery requires authoritative recovery
([queue tests](../../UndoKitTests/HistoryApplicationSessionQueueTests.swift)).

## Changes to review at [D3](https://github.com/Folio-Suite/UndoKit/issues/80)

The examples illustrate proposed calls and outcomes for the maintainer review.
Keep existing payloads readable throughout.

| Evidence at this revision | Caller impact and migration cost |
| --- | --- |
| [Opening](../../UndoKit/Modules/Sessions/HistorySessionOwnership.swift) passed `.existing` to the lease yet created History and reached `.ready`. | Supply the document mode once, for example `open(documentURL: url, mode: .existing, lease: lease)` with no second mode in setup. Update setup builders. Preserve explicit `scopeMode: .create` for a new scope in an existing store. |
| Supplying only `atomicGroupExecutor` produced `.blocked` with `.invalidInput` after creating SQLite. The [router](../../UndoKit/Modules/HostAdaptation/HistoryFamilyRouter.swift) validates the pair too late. | Validate both callbacks before acquiring the store. Mixed hosts supply `atomicGroupExecutor: apply, atomicOutcomeLookup: lookup` together. Single-family hosts omit both. Keeping the labels avoids caller changes for valid setups. Keep atomic receipt semantics. |
| Empty Undo, Redo, [settlement](../../UndoKit/Modules/Transactions/HistoryAdmittedExecution.swift), [discard](../../UndoKit/Modules/NativeEditing/HistoryNativeRecovery.swift) and an actual host refusal all returned `.rejected`. | Handle `.noChange` quietly and reserve `.rejected` for host refusal. Update exhaustive result switches, sample no-op paths and tests. Preserve recorded rejection and prerequisite semantics. |
| [Session status](../../UndoKit/Modules/Sessions/HistorySessionPresentation.swift) combines snapshot and live flags. A local Redo at baseline can enable document Redo. A draft can create an Undo step despite an empty durable stack. | For a button invoking `await session.undo()`, check whether Undo can follow draft settlement. Use `binding.undoManager.canUndo` or `canRedo` for editor controls. Recheck bindings, names, composition and rejected drafts. Hosts still decide whether a draft has semantic effect. |
| [V2](../../UndoKitPersistence/Resources/History.xcdatamodeld/HistoryV2.xcdatamodel/contents) generates 12 public aliases. The client compiled `let _: HistoryActionRecordCoreDataPropertiesSet = NSSet()`. | Hide generated aliases only if model identity, runtime mapping and [0.2.0 upgrades](../../UndoKitTests/HistoryMigrationTests.swift) remain intact. Replace accidental alias usage with `NSSet` or `NSManagedObject`. Ordinary hosts have no source change. |
| SwiftPM Debug exposes [two handle methods](../../UndoKit/Interface/Application/HistoryCommands.swift) and [one engine method](../../UndoKit/Interface/Advanced/Transactions/HistoryDebugFailureInjection.swift) for finalization failure injection. | Require explicit Debug opt-in. Gate `submitGroupWithInjectedFinalizationFailure(_:)` in [Durable Notes](../../Examples/DurableNotes/Sources/DurableNotesCore/NotesDocumentLease.swift) and tests with the same opt-in as the library. Verify ordinary Debug and Release omit all three. |

### Who presents each string

- **UndoKit** owns duplicate and missing-editor messages in the
  [UIKit](../../UndoKit/Interface/Application/SwiftUI/NativeHistorySwiftUI.swift)
  and [AppKit](../../UndoKit/Interface/Application/SwiftUI/NativeHistorySwiftUIAppKit.swift)
  SwiftUI containers. Localize visible and spoken text in both distributions.
  AppKit changes the missing-editor text but retains the duplicate-editor
  accessibility label. A host rendering `NativeHistorySwiftUIEditor(textView: editor)`
  keeps its call unchanged. Update resources and check VoiceOver in both states.
- **The host** resolves stable presentation metadata through
  `session.setNativeActionNameResolver` at open and language changes.
  [Native menus](../../UndoKitTests/HistorySessionActionNameTests.swift)
  supply generic Undo/Redo and platform phrasing. Editors own live names.
  Preserve user-authored text and Checkpoint names. Localize host-generated
  names, controls, accessibility labels and recovery guidance in the host.
- **Sample apps** currently display [raw states](../../Examples/DurableNotes/UIKit/Sources/NotesUIKitController.swift)
  and [error descriptions](../../Examples/DurableNotes/Sources/DurableNotesApp/main.swift).
  For `.migrationRequired`, explain the upgrade choice. Keep technical detail
  in privacy-aware logs. Replace title-based control checks with stable identifiers
  when translating the samples. No framework API change. Never translate family,
  codec, mapping, resource or automation identifiers.

## Remaining decisions

**Older payloads.** [Operation registration](../../UndoKit/Modules/HostAdaptation/HistorySessionOperation.swift)
selects one Command and effect version per family. The
[envelope](../../UndoKit/Modules/HostAdaptation/HistoryCodecEnvelope.swift)
requires exact codec ID and configuration before invoking a decoder. Changing
only the effect codec ID reopened ready with Undo enabled. Undo returned
`.failed` at delivery with `.compatibility` and `.usable`, leaving the counter
at 3. Restoring the reader allowed Undo to 0 and Redo to 3.

Should 1.0 add same-family versioned readers or document distinct families?
Registering `[old.erased, next.erased]` under different family IDs and writing
11 more worked across a fresh open. Two Undos and two Redos yielded 3, 0, 3,
14. After a lost reply, both registrations answering for the same token kept
reconciliation suspended. One authoritative answer reopened ready at 21
without repeating the effect. Distinct families cost hosts continued readers
and family-specific receipt lookup. Same-family dispatch costs a new registration
contract and tests for old effects, drafts, pending recovery and unknown versions.
For example, a counter host could keep the same family and one receipt owner,
use both codecs for reads and select the newer codec for writes. This is
illustrative pseudocode for D3. The current API cannot register both this way.

```swift
register(family: "probe.delta", effectReaders: [v1, v2], effectWriter: v2, handler: counter)
```

**Live reuse.** [Matching](../../UndoKit/Interface/Application/HistorySession.swift)
ignores limits. Repeating a live open with `maxMembers` reduced from 100 to 1
returned the original session and accepted two members. Should a mismatch
refuse sharing? Hosts would need one consistent limits value per store.
Separately, rebuilding an identical configuration after creation under
`/private/tmp` changed the normalized URL prefix to `/tmp` and produced
`.identityConflict`. Starting under `/tmp` shared correctly. Test stable
parent resolution before and after creation alongside [alias coverage](../../UndoKitTests/HistoryApplicationSessionTests.swift).
Callers can reuse the original configuration. A normalization fix would need
file-identity regressions for distinct stores and symlinks.

[Receipt checks](../../UndoKit/Modules/Sessions/HistorySessionStoreOwner.swift)
apply to `.existing` scope opens when `acceptedTokens` is supplied. An empty
set for an edited scope blocked fresh opening. Reusing the live owner skipped
the check. For independently synced files use the configure overload and a
generation-checked receipt snapshot, then close and reopen to validate a changed pair.

**0.2.0 continuity.** Follow the [migration contract](../history-compatibility.md).
On `.migrationRequired`, obtain host authorization, close writers and coordinate
the matched files. Call `try await HistoryStore.migrate(from: old, to: fresh, workingIdentity: id)`.
Retry interrupted migration with the same paths and identity. Preserve the
`.retired` family and matched pre-upgrade document and resources through verified
receipt-aware reopen and durable URL switch. Structural migration cannot replace
host readers. Never recreate missing or incompatible History as recovery.

## Compiler inventory and validation

Release counts include members, overloads, cases, protocol requirements, nested
types and the two SwiftUI extensions. Rows group by outermost type.
Each platform exposes 78 top-level nominal types and 12 generated aliases.

| Area and examples | Top-level declarations | macOS | iOS Simulator |
| --- | ---: | ---: | ---: |
| Application · `HistorySessions`, `HistorySession`, `HistoryCommands`, `HistoryField`, `HistoryAttachment` | 14 | 104 | 104 |
| Platform · text view, binding, `NativeHistorySwiftUIEditor`, `View.nativeHistory`, `EnvironmentValues.nativeHistoryUndoManager` | 3 | 32 | 28 |
| Hosting · `HistoryOperation`, `HistoryCodec`, typed handlers, local operations, `HistoryHostRegistry` | 12 | 57 | 57 |
| Owners · `HistorySessionAdvanced`, `HistoryStore`, `HistoryEngine`, `HistoryTransactions`, limits and modes | 11 | 118 | 118 |
| Shared · `HistoryCommand`, `HistoryHost`, `HistoryReceipt`, `HistorySnapshot`, `HistoryFailure`, delivery and result values | 16 | 100 | 100 |
| Retention · `HistoryReading`, `HistoryRetentionManaging`, entries, checkpoints, holds, references, recovery and display names | 22 | 126 | 126 |
| Generated · `HistoryFoundationFrameworkSet`, `HistoryCoreDataFrameworkManagedObject`, ten `History…RecordCoreDataPropertiesSet` aliases | 12 | 12 | 12 |
| **Total** | **90** | **549** | **545** |

Release identifier sets matched across routes per platform. Native Debug matched
Release. SwiftPM Debug had 552 and 548 respectively. It adds
`submitWithInjectedFinalizationFailure(_:)` on both `HistoryCommands` and
`HistoryEngine` plus the grouped handle method.

To reproduce on arm64, use separate scratch or Derived Data directories for
each route and platform. Build Debug and Release with `swift build --product UndoKit`
(add `--sdk` with the simulator SDK path and `--triple arm64-apple-ios17.0-simulator`
for iOS) and `xcodebuild -project UndoKit.xcodeproj -scheme UndoKit` for macOS
and generic iOS Simulator with `ARCHS=arm64 CODE_SIGNING_ALLOWED=NO`.
For each product use an empty output directory and the matching SDK and target
(`arm64-apple-macosx14.0` or the simulator triple). Set `search` to `-I` for
the package or `-F` for the native product directory.

```sh
xcrun swift-symbolgraph-extract -module-name UndoKit -target "$target" -sdk "$sdk" \
  "$search" "$products" -minimum-access-level public -skip-synthesized-members -output-dir "$out"
jq -s '[.[].symbols[]] | unique_by(.identifier.precise) | length' "$out"/UndoKit*.symbols.json
```

This includes `UndoKit@SwiftUICore`, excludes SPI and counts no relationships.
The independent macOS Swift 6 client used the public package, complete concurrency
checking, disposable V2 stores, a recording lease and in-memory actor receipts
across session lifetimes. It simulated lost replies within one process.
The reader example uses the `/private/tmp` run. The separate `/tmp` run accepted
an extra two-member group while probing the changed limit.
macOS 27.2.1, Xcode 27.2 (27B52) and Apple Swift 6.4.2 were installed.
[The toolchain check](../../scripts/check-toolchain.rb) requires 27.1 and 6.4
and failed. No crash, migration, hardware, VoiceOver, binary or release
qualification is claimed. API freeze and exact-candidate R1 approval remain separate.
