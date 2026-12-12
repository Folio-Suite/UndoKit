<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Durable Notes for UIKit

A runnable iPhone/iPad UIKit host using the same `DurableNotesCore` as the
[AppKit sample](../README.md). Each `UIWindowScene` owns an independently
persisted title/body note, authoritative receipts and UndoKit history. The
framework receives opaque commands; the host owns the domain and its storage.

## Build and run

Open `DurableNotesUIKit.xcodeproj` to run the native target in Xcode. It uses
Swift 6 complete concurrency checking, targets iOS 17 and supports iPhone and
iPad. From the repository root, these commands use the standard iOS Simulator
for the selected Xcode installation.

```sh
ruby scripts/run-durable-notes-uikit.rb --launch
ruby scripts/run-durable-notes-uikit.rb
ruby scripts/run-durable-notes-uikit.rb --configuration Release
```

Use **Finish sample after graceful close** before starting a new check run. The
runner refuses an already running sample during checks. The finish control
drains and closes every owner before the example exits. Release deliberately
delayed work before using it.

Builds use the locked stable shared `UIKitNotes` cache under
`~/Library/Developer/Xcode/DerivedData/UndoKit`. `UNDOKIT_DERIVED_DATA` overrides
the shared root. The app embeds one dynamic `UndoKit.framework`; the runner
removes absolute build/toolchain runtime search paths, verifies the signed
bundle, and checks the installed runtime's actual loaded path. These are
source-package checks. See the [installation guide](../../../docs/installation.md)
for the other distribution options.

Interactive state is inside the app container's
`Library/Application Support/DurableNotesUIKit/Interactive`. A scene's persisted
identifier selects its document directory. A registry and restoration activity
identify existing documents; restoration refuses an unavailable document
instead of creating a new scope. Preserve `Note.json`, `History.sqlite` and
`Owner.lock` together. The shared core acquires single-writer ownership before
opening/creating state; restored documents use an existing-only open path.

## Editing and routing

The [framework UIKit binding](../../../docs/uikit-history-binding.md) supplies
`NativeHistoryTextView`, a standard UITextView adapter overriding only its manager
getter. UIKit owns input, selection, paste, marked composition and the original
fine-grained live Undo stack. Native keyboard assistant Undo/Redo uses that live
stack until settlement, including Redo after Undo reaches the original value.

**Commit / retry typing**, focus entering another bound editor, and a semantic
action request settlement. Ending editing alone can leave the draft open.
**Apply grouped example** settles prior typing before proposing a two-field
Note group. Toolbar Undo/Redo follows the focused editor or document.
**Local scratch** keeps its own Undo route even when its stack is empty.

**Reject next edit** records authoritative proof of no effect. Active rejection
preserves usable local Undo/Redo and exact rejected evidence; a later explicit
boundary may prepare a new Command. Uncertainty blocks editing/inverses without
clearing live history or losing focus. Restored journals require explicit retry
or discard before new editing, including journals containing rejected intent.
The sample's synchronous commit callback can defer settlement until marked
text composition finishes. An awaited binding commit returns busy while a
bound editor has marked text.

**Delay next edit** and **Release delayed outcome** exercise asynchronous
acceptance. The framework delegate barrier blocks native user editing while
admitted work is pending; host programmatic edits use typed command handles. Scratch
and other scene scopes remain independent. Debug's finalization-failure seam
preserves accepted receipt evidence. A failed writable context requires an explicit
**Close / reopen**; clean existing-only acquisition finalizes the original group
with the original receipt bytes and no new delivery callbacks. The seam is
available in Debug.

## Scenes, ownership, and recovery

The app owns `HistorySessions`. The domain lease owns Note meaning,
receipts and exclusive document acquisition; UndoKit owns draft journaling,
admission, settlement, draining, and recovery retention. Scene adapters supply
platform availability, restoration mapping, protected-content visibility, and
background-task budgets.

**New independent scene** requests an actual UIKit scene; its durable scope
remains independent. Backgrounding requests closure. The sample drains admitted
work and preserves unsettled or marked values. Foregrounding reopens existing
history after closure succeeds. Disconnect captures the draft and releases the
presentation's recognized native callbacks. The journal preserves values and
Command evidence for recovery.

The framework uses field journals bound to the scope, working identity, generation,
field, and mapping. Unsupported journal formats block editing and preserve
their bytes. Preserve `Note.json`, `History.sqlite`, `Owner.lock`, and available
field journals together. An unavailable existing document remains recorded in
the discovery registry.

Complete file protection is requested for the document directory, current store
files/ownership files, atomic host replacements and typed journal. Simulator
attributes are recorded as observations; physical device-lock behavior remains
unqualified. Background budget expiry does not cancel delivered work or certify
closure merely because time elapsed.

## Checks and evidence

Each check uses a fresh fixture and app bundle identity. It retains logs under
the shared Derived Data root in `Evidence/UIKitNotes`. `Setup.json` records
source identity, toolchain, configuration, simulator, and signed binary hashes.
`Fixture/Report.json` records the installed UndoKit path, runtime observations,
scene identities, lifecycle transitions, and file protection attributes. On
failure, inspect the run's logs and `CheckStage.txt`.

The installed app exercises live and durable Undo/Redo, marked text, focus
transfer, rejection, delayed outcomes, recovery and reopen. On iPad the runner
opens a second actual `UIWindowScene` to check independent scopes. It also
switches to Settings and back to observe background drain, closure, and
existing-only foreground restoration. The report identifies injected data
protection and background budget cases separately from actual OS transitions.

Run the runner's fixture-based regression checks from the repository root with
`ruby scripts/test-uikit-runner.rb`. Use the installed report for UIKit runtime
evidence and the [release qualification policy](../../../docs/release-qualification.md)
for physical input, device lock, OS, and distribution coverage.
