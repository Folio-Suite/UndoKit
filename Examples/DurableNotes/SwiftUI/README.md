<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Durable Notes in SwiftUI on iPhone and iPad

Open `DurableNotesSwiftUI.xcodeproj` in Xcode and run the
`DurableNotesSwiftUI` scheme. It links the UndoKit source package and the shared
`DurableNotesCore` domain package. Deployment starts at iOS/iPadOS 17. Leave
Xcode's Derived Data setting at its system default.

From the repository root, these commands use the standard iOS Simulator for the selected Xcode installation.

```sh
ruby scripts/run-durable-notes-swiftui-ios.rb --launch
ruby scripts/run-durable-notes-swiftui-ios.rb
ruby scripts/run-durable-notes-swiftui-ios.rb --configuration Release
```

The runner records the selected simulator and runtime, build configuration,
source hashes and an independent `Note.json` readback under
`~/Library/Developer/Xcode/DerivedData/UndoKit/Evidence/DurableNotesSwiftUIiOS`.
Xcode resolves its configured default build location. A check boots the
simulator when needed and shuts it down only if it started that simulator.

## Small integration boundary

Each scene owns one `SwiftUINotesOwner` through `@StateObject`. That owner retains
the standard native text controls, `NativeHistoryUIKitBinding` and
`HistorySession`; transient SwiftUI value views only present them.
`NativeHistorySwiftUIEditor(textView:)` wraps the standard UIKit control. SwiftUI
values hold a weak editor reference, while the mounted native container retains
its subview. The scene owner keeps the editor alive between presentations.
UIKit owns text input, selection, composition, paste, and live Undo callbacks.

Same-turn `.id` replacement can create the new native container before SwiftUI
dismantles the old one. The adapter keeps a weak waiting presentation and mounts
it as soon as the old presentation releases the editor. Simultaneous active
presentations display an attachment diagnostic instead of stealing the editor.

Create an attachment with `session.attach(owner:statusDidChange:)`, then await
`attachment.bindUIKit(editors:localEditors:)` once per presentation. Supply
typed title and body fields that read their authoritative value and revision.
Observe status through the attachment. Present each native editor in one place
at a time. Each independent scene in this sample has its own editors and scope.

Apply `.nativeHistory(binding)` to SwiftUI command controls and read
`@Environment(\.nativeHistoryUndoManager)` for those buttons. Native keyboard
assistant and responder actions route through the editor's `undoManager`.

The sample observes the facade's `NSUndoManagerCheckpoint` notifications and
native editing begin/end notifications to refresh the SwiftUI buttons' local
eligibility state. Native Undo can change `canUndo` and `canRedo` while the
durable status text stays identical. When native Undo reaches the original
value in a fresh note, the live Undo button disables and Redo becomes available.
Rebuilding the editor presentation releases focus, so both live buttons disable
until refocusing an editor supplies its native route again.

## Transactions and lifetime

Typing and native Undo/Redo stay local while the editing transaction is open.
**Commit typing**, entering another bound editor, or explicit durable Undo
requests settlement of the draft as one Undo Group. Ending editing alone can
leave the draft open. The binding defers SwiftUI editing-end handling so remounts
and navigation can preserve native callbacks. After focus enters a different
bound editor, new input waits for settlement.

On backgrounding or protected-data unavailability, the scene requests closure
and drains admitted work. Once closure succeeds and access returns, it opens a
replacement session for the same scope. Unsettled drafts reopen with an explicit
retry or discard decision. A real presentation teardown calls
`binding.disconnect()` and requests closure. The application-level
`HistorySessions` collection retains blocked owners until closure succeeds.

Scene IDs use `@SceneStorage`, read inside the mounted task. A durable registry
separates creation from existing-only restoration. Missing original stores and
unreadable registry data refuse opening instead of creating replacement data.
The example's protected-data policy hides content and disables native document
commands immediately; the domain lease retains its original scope and receipts.

## What the installed checks observe

The in-app checks use actual UIKit text controls inside the SwiftUI host. They
exercise local native Undo/Redo, coarse acceptance, durable Undo/Redo, reopen,
view reconstruction/navigation, visible-editor focus changes, scratch priority,
marked ranges, rejection, delayed admission, Debug finalization uncertainty,
original-storage preservation and injected protected-data policy. A failed
writable context requires complete close and existing-only reopening; the checks
require unchanged receipt bytes and zero new host delivery callbacks. The runner
also performs an actual Settings background/foreground transition. The iPad
route requests a second real `UIWindowScene` and verifies a separate durable
scope; the iPhone route records that multi-window isolation belongs to iPad.

A journal-path obstruction checks that the scene owner, editor, binding, and
hosting controller can be released while the application retains the blocked
session and lease. Once the obstruction is removed, the check closes the
session, reopens the draft, and retries it exactly once.

The report distinguishes programmatic `insertText` and `setMarkedText`, injected
protection changes, and actual background transitions. Use its source, runtime,
and configuration to identify each run. See the
[release qualification policy](../../../docs/release-qualification.md) for
physical input and device questions.
