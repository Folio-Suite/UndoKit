# ``UndoKit``

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Durable Undo and Redo for Swift apps, with the native editing behavior people expect.

Let someone type, undo a few keystrokes, commit an edit, and reopen the document
later with its application history intact. UndoKit coordinates that history while
your app owns its model and datastore.

## Build your first integration

Start with <doc:InstallingUndoKit>, then follow <doc:FirstUndoGroup>. The guide
uses the persisted **Durable Notes** example so you can run the code and inspect
the resulting document and receipts. Continue with the guide for your presentation.

| Your app | Continue here |
| --- | --- |
| AppKit windows and text views | <doc:AppKitIntegration> |
| UIKit view controllers and scenes | <doc:UIKitIntegration> |
| SwiftUI on Mac, iPhone or iPad | <doc:SwiftUIIntegration> |

@Image(source: "HistoryOwnership", alt: "The application retains one History Session per document scope. Windows and SwiftUI views attach to that session. Typed commands reach the host, which commits domain data and outcome receipts together; UndoKit stores history separately.")

Use app-owned ``HistorySessions`` to retain one shared ``HistorySession`` for a
document. Every window or scene attaches through its own ``HistoryAttachment``.
Disconnect each attachment when its presentation ends. Await session closure at
the document boundary.

## What you implement

Your host defines the operations your app understands, applies each complete
Undo Group atomically, and stores authoritative outcome receipts with its data.
Register the operation once per session. Editing code receives a typed
``HistoryCommands`` handle bound to the current History Generation. Native text
bindings use the same operations at editing boundaries.

UndoKit supplies ordering, durable History, native UndoManager routing, draft
journaling and recovery coordination for registered operations. See
<doc:HostingYourModel> for the host adapter, payload readers, and receipt contract.

## When something goes wrong

Await the result of each submission and observe ``HistorySessionStatus`` for
editing readiness. An accepted Command may still need an authoritative presentation
refresh. If the outcome is unresolved, reconcile the original Command through its
session. See <doc:RecoveryAndStorage> for draft decisions and closure.

Use the session's ``HistorySessionAdvanced`` capabilities for browsing, checkpoints,
and retention beyond ordinary Undo and Redo. See <doc:RetainedHistoryAndResources>
for a recovery and resource cleanup workflow.

## Beta support

These guides describe the 1.0 source API. For a supported upgrade from beta
history or the qualification limits for this source, see <doc:PreviewCompatibilityAndSupport>.

## Topics

### Get started

- <doc:InstallingUndoKit>
- <doc:FirstUndoGroup>
- <doc:AppKitIntegration>
- <doc:UIKitIntegration>
- <doc:SwiftUIIntegration>
- <doc:HostingYourModel>

### Application and document ownership

- ``HistorySessions``
- ``HistorySession``
- ``HistorySessionConfiguration``
- ``HistorySessionSetup``
- ``HistoryHostLease``
- ``HistorySessionStatus``
- ``HistorySessionPhase``

### Commands and native editing

- ``HistoryOperation``
- ``HistoryCommands``
- ``HistorySubmissionResult``
- ``HistorySnapshot``
- ``HistoryAttachment``
- ``HistoryField``
- ``HistoryFieldSnapshot``
- ``NativeHistorySwiftUIEditor``

### Recovery and retained history

- <doc:RecoveryAndStorage>
- <doc:RetainedHistoryAndResources>
- <doc:PreviewCompatibilityAndSupport>
- ``HistoryFailure``
- ``HistorySessionAdvanced``
- ``HistoryReading``
- ``HistoryRetentionManaging``
- ``HistoryRecoveryPlan``

### Advanced host integration

- ``HistoryOperationHandler``
- ``MainActorHistoryOperationHandler``
- ``HistoryCodec``
- ``HistoryTransactions``
- ``HistoryStore``
- ``HistoryEngine``
