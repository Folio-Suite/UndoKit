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
