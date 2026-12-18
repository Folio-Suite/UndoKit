# ``UndoKit``

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Durable Undo and Redo for Swift apps, with the native editing behavior people expect.

Let someone type, undo a few keystrokes, commit an edit, and reopen the document
later with its application history intact. UndoKit coordinates that history while
your app owns its model and datastore.

## Choose an entry point

Suppose someone is typing in one window and chooses Undo in another.
Who decides what happens to the unfinished edit?

- **Application API.** Let UndoKit coordinate editing. Use ``HistorySessions`` and a shared
  ``HistorySession``. The session settles a bound editor’s draft before a
  dependent document operation can proceed. A rejected draft stops that Undo
  from reversing an older edit. Buttons and inspectors can submit typed
  Commands through the same session. Start with <doc:FirstUndoGroup>.
- **Transaction API.** Coordinate editing in your app. Use ``HistoryEngine`` directly when your
  app already manages draft recovery, focus and the timing of document operations.
  Open the engine directly or through ``HistoryStore`` and submit complete Commands
  through ``HistoryTransactions``. The engine orders transactions, records durable
  Undo Groups and reconciles interrupted work with your ``HistoryHost``.

A custom editor can stay on the application API. Bind one rich paragraph with
``HistoryFieldBinding`` to participate before mutation, or submit a finished
Command if the app protects the draft itself. See <doc:HostingYourModel>.
With either entry point your app validates edits and saves its data and receipts
together. Each history scope has one live owner. For advanced work on a document
that already has a session, use ``HistorySession/advanced`` on that session.

## Build your first integration

Start with <doc:InstallingUndoKit>, then follow <doc:FirstUndoGroup>. Run
**Durable Notes** to see how an edit, its Undo and its Redo survive reopening.
Choose a guide for your app’s presentation framework.

@Row {
    @Column {
        **AppKit**

        <doc:AppKitIntegration>

        Connect text views to the window’s responder chain.
    }

    @Column {
        **UIKit**

        <doc:UIKitIntegration>

        Commit drafts and preserve work when a scene backgrounds.
    }

    @Column {
        **SwiftUI**

        <doc:SwiftUIIntegration>

        Keep the editor and its Undo stack across view updates.
    }
}

## Share one session across presentations

@Row {
    @Column {
        Keep a ``HistorySessions`` collection in the app. Share one ``HistorySession``
        across the document’s presentations. Each window or scene keeps its
        own ``HistoryAttachment``.
        Disconnect the attachment when the presentation ends. Close the session
        when the document closes.

        Register each operation once per session. A ``HistoryCommands`` handle
        belongs to the current History Generation. Native text bindings use
        the same operations at editing boundaries.
    }

    @Column {
        @Image(source: "HistoryOwnership", alt: "The application retains one History Session per document scope. Windows and SwiftUI views attach to that session. Typed commands reach the host, which commits domain data and outcome receipts together. UndoKit stores history separately.")
    }
}

### What the host commits

Your host applies each complete Undo Group atomically and saves authoritative
outcome receipts with its data. UndoKit orders submissions, routes native Undo,
journals drafts and coordinates recovery. See <doc:HostingYourModel> for the host
adapter, payload readers and receipt contract.

## When something goes wrong

Await the result of each submission and observe ``HistorySessionStatus`` for
editing readiness. An accepted Command may still need an authoritative presentation
refresh. If the outcome is unresolved, reconcile the original Command through its
session. See <doc:RecoveryAndStorage> for draft decisions and closure.

Use the session's ``HistorySessionAdvanced`` capabilities for browsing, checkpoints,
and retention beyond ordinary Undo and Redo. See <doc:RetainedHistoryAndResources>
for a recovery and resource cleanup workflow.

## Upgrade from a beta

These guides describe the 1.0 source API. For a supported upgrade from beta
history or the qualification limits for this source, see <doc:PreviewCompatibilityAndSupport>.

## Topics

### Get started

- <doc:InstallingUndoKit>
- <doc:FirstUndoGroup>
- <doc:HostingYourModel>

### Connect native editors

- <doc:AppKitIntegration>
- <doc:UIKitIntegration>
- <doc:SwiftUIIntegration>
- ``HistoryAttachment``
- ``HistoryField``
- ``HistoryFieldSnapshot``
- ``HistoryFieldBinding``
- ``NativeHistorySwiftUIEditor``
- ``HistoryNativeActionNames``

### Own a document session

- ``HistorySessions``
- ``HistorySession``
- ``HistorySessionConfiguration``
- ``HistorySessionSetup``
- ``HistoryHostLease``
- ``HistorySessionEntry``
- ``HistorySessionStatus``
- ``HistorySessionPhase``

### Submit edits and observe results

- ``HistoryOperation``
- ``HistoryCommands``
- ``HistoryLocalOperation``
- ``HistoryLocalCommands``
- ``HistorySubmissionResult``
- ``HistoryReceipt``
- ``HistorySnapshot``

### Implement typed host operations

- ``HistoryOperationHandler``
- ``MainActorHistoryOperationHandler``
- ``HistoryTypedOperationHandler``
- ``AnyHistoryOperation``
- ``HistoryOperationContext``
- ``HistoryOperationMetadata``
- ``HistoryTypedEffect``
- ``HistoryPreparedEffects``
- ``HistoryRecoveryEffect``
- ``HistoryTypedOutcome``
- ``HistoryCodec``

### Handle interrupted work and upgrades

- <doc:RecoveryAndStorage>
- <doc:PreviewCompatibilityAndSupport>
- ``HistoryFailure``
- ``HistoryFailureCause``
- ``HistoryFailureStage``
- ``HistoryScopeDisposition``

### Browse and retain history

- <doc:RetainedHistoryAndResources>
- ``HistorySessionAdvanced``
- ``HistoryReading``
- ``HistoryRetentionManaging``
- ``HistoryEntry``
- ``HistoryEntryKind``
- ``HistoryReadIdentity``
- ``HistoryBranchQuery``
- ``HistoryBranchPage``
- ``HistoryBranchCursor``
- ``HistoryBranchPosition``
- ``HistoryBranchLink``
- ``HistoryBranchNode``
- ``HistoryBranchCheckpoint``
- ``HistoryBranchRecovery``
- ``HistoryRecordingMode``

### Protect checkpoints and resources

- ``HistoryCheckpoint``
- ``HistoryCheckpointInfo``
- ``HistoryRetentionHold``
- ``HistoryRetentionPolicy``
- ``HistoryConsolidationResult``
- ``HistoryObjectReference``
- ``HistoryRequiredObject``
- ``HistoryRequiredObjectPage``

### Reconstruct a past state

- ``HistoryRecoveryPlan``
- ``HistoryReconstructionEvidence``
- ``HistoryRecoverySource``
- ``HistoryRecoveryTarget``
- ``HistoryRecoveryDirection``
- ``HistoryRecoveryPage``
- ``HistoryRecoveryStep``
- ``HistoryRecoveryMaterial``

### Work directly with transactions

- ``HistoryTransactions``
- ``HistoryEngine``
- ``HistoryHost``
- ``HistoryHostRegistry``
- ``HistoryCommand``
- ``HistoryMember``
- ``HistoryPayload``
- ``HistoryDelivery``
- ``HistoryDeliveryKind``
- ``HistoryToken``
- ``HistoryEffect``
- ``HistoryHostOutcome``
- ``HistoryResult``

### Open and inspect storage

- ``HistoryStore``
- ``HistoryStoreAccess``
- ``HistoryOpenMode``
- ``HistoryScopeOpenMode``
- ``HistoryScopeInspection``
- ``HistoryLimits``
- ``HistoryStoreFootprint``
