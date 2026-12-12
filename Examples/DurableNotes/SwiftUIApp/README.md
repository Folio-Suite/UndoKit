<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Durable Notes in SwiftUI on macOS

A minimal SwiftUI window content host backed by standard AppKit editors and the
[supported SwiftUI integration](../../../docs/swiftui-appkit-history-binding.md).
It shares the independently persisted Note semantics, receipts and native session
with the [AppKit example](../README.md).

```sh
ruby scripts/run-durable-notes-swiftui-macos.rb --launch
ruby scripts/run-durable-notes-swiftui-macos.rb --check
ruby scripts/run-durable-notes-swiftui-macos.rb --check --configuration Release
```

The runner uses the established shared build root and records exact source,
dirty-file hashes, configuration, toolchain and signed executable/library hashes
in `Evidence/DurableNotesSwiftUI`. It installs a signed source-package app at
`~/Library/Developer/Xcode/DerivedData/UndoKit/DurableNotesSwiftUI/Installed/Debug/Durable Notes SwiftUI.app`.
Use the corresponding `Release` path for Release. No custom Xcode Derived Data
location is required. Quit the app before replacing its generated bundle.

Interactive files live in
`~/Library/Application Support/UndoKit-DurableNotes-SwiftUI`. Launch the executable
with `UNDOKIT_SWIFTUI_NOTES_ROOT=/tmp/a-fresh-fictional-fixture` to isolate a run.
Existing documents use existing-only acquisition through the shared discovery
registry. Never reset a document by deleting only its host state or history.

Type `Alpha` in Body, use standard Cmd-Z/Shift-Cmd-Z and inspect the real Edit
menu at the baseline. No durable application is delivered for these live steps.
**Rebuild SwiftUI editor views** forces `.id` reconstruction; the same editor,
selection and live manager survive. **Commit typing** requests one durable group.
After acceptance and refresh, native Undo/Redo uses durable history. Editing end,
focus entering another bound editor, and semantic requests can also settle a
draft. **Apply grouped example** changes both note fields in one group. The
focused scratch editor keeps its own Undo route even when its stack is empty.

The recovery, marked-text, delayed-outcome, rejection and close/reopen buttons
follow the AppKit example's observation sequence. Debug additionally demonstrates
accepted-effect/failed-finalization reconciliation at the real history save
boundary. A failed writable context requires **Close / reopen**; clean acquisition
finalizes the exact existing receipt with zero new host delivery callbacks.
Uncertain replies on a still-writable store can reconcile in place.
The owner renders authoritative text only when its value changes, preserving
native selection during unchanged refreshes.

Closing a window releases its SwiftUI graph, editors and binding. The application
retains complete blocked session/lease ownership without retaining all closed
editors. File > Open Document A/B reattaches those identities. Graceful app quit
refuses unresolved closure. **Close / reopen** closes and opens a replacement session for the same scope
and attaches a fresh presentation; retained drafts require an explicit
Retry/Discard decision. Release intentionally delayed outcomes before quitting.

`--check` runs public-session/native-binding tests and the installed SwiftUI app
with actual `NSHostingView` content. Its retained `NativeReport.json` records native
control/responder observations, real SwiftUI identity reconstruction, independent
host receipts/reopen, runtime architecture and loaded embedded UndoKit identity.
Weak teardown tests dispose a real SwiftUI host while blocked recovery retains
unknown registration evidence. The installed composition checks use programmatic
`NSTextInputClient` marked text. See the
[release qualification policy](../../../docs/release-qualification.md) for
broader OS, input, and distribution coverage.
