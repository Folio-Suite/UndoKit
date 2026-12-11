<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Architecture review for UndoKit 1.0

[Issue #78](https://github.com/Folio-Suite/UndoKit/issues/78) revisited at
`e69715a84b0cbedaa3dc8d736034a49d4602eb30`. V2 refused incomplete Undo and
Redo groups in both probes. Suspension, inverse budgets and cancellation
cleanup still need work.
These recommendations go to [D3](https://github.com/Folio-Suite/UndoKit/issues/80).

## Findings since 1914677

**Keep damaged scopes suspended.** After deleting one Action from a two-member
group, [Undo and Redo](../../UndoKit/Modules/Transactions/HistoryDelivery.swift)
each refused delivery with `corruptHistory`. A sibling scope accepted a Command.
The [existing regression](../../UndoKitTests/HistoryMaterialBindingTests.swift)
covers initial refusal. In a further probe, `reconcile()` returned nil and
restored availability. After another refusal, reopening also cleared suspension
and a new Command reached the host. The result was the same with persisted
heads and with the fallback query after switching Recording Off then On.

[Unsuspension](../../UndoKit/Modules/Transactions/HistoryAvailability.swift)
checks tracked head identity and state alone. Reuse the complete group check
for eligible targets on both paths before clearing suspension. This adds reads
during recovery and keeps healthy scopes independent. D3 should identify a safe
recovery route for damage with no pending transaction. During suspension the
[generation controls](../../UndoKit/Modules/Transactions/HistoryGenerationChanges.swift)
refused both `clearHistory` (`busy`) and `resetUnresolvedHistory` (`invalidInput`).

**Make each inverse fit.** With `maxPayloadBytes = 16`, two one-byte inputs
producing nine Undo bytes and one Redo byte *each* passed
[acceptance](../../UndoKit/Modules/Transactions/HistoryFinalization.swift).
Undo was available but failed admission with `capacity` before host delivery.
Swapping sizes broke Redo after a successful Undo. Both failures survived
reopening and also occurred in live Recording Off sessions. Eight bytes per
member in each direction worked.

Acceptance permits 32 combined bytes while
[Command validation](../../UndoKit/Modules/Storage/HistoryScopeStorage.swift)
permits 16 per group. Share a per-direction budget with hosts so they can check
encoded effects before committing. Preserve evidence if acceptance already
happened. At D3, resolve how to admit existing asymmetric groups safely,
including migrated 0.2.0 effects. Simply relaxing admission can exceed the
[prepared manifest](../../UndoKit/Modules/Storage/HistoryPreparedManifest.swift)
reader’s 64 MiB aggregate payload ceiling.

**Finish compacting terminal cancellations.** The host returned a usable
failure before applying any of 32 Commands, each with 4 KiB of input and 4 KiB
of display data. Reopening showed no prepared manifests or Actions. It still
held 131,072 presentation bytes and 1,024 digest bytes. Exact retries returned
the recorded failure. A changed fingerprint conflicted. Neither path called
the host again.

Share terminal cleanup across usable failures,
[prepared cancellation](../../UndoKit/Modules/Transactions/HistoryReconciliation.swift)
and [V1 conversion](../../UndoKit/Modules/Storage/HistoryV1ConversionOperations.swift).
Drop display material after validating legacy data. Preserve retry identity,
failure details and all unresolved evidence. This saves logical bytes without
promising file shrinkage.

## Ownership and recovery trace

- Under [ADR 0007](../adr/0007-shared-native-history-coordination.md), the
  [session](../../UndoKit/Interface/Application/HistorySession.swift) reserves FIFO
  order [before encoding](../../UndoKitTests/HistoryApplicationSessionQueueTests.swift).
  [Native settlement](../../UndoKit/Modules/NativeEditing/HistoryNativeSettlement.swift)
  waits for composition and journals a draft before submitting its Command.
  [Presentation](../../UndoKit/Modules/Sessions/HistorySessionPresentation.swift)
  combines live and durable availability only when ready, preserving
  [ADR 0006](../adr/0006-uikit-live-and-durable-undo.md).
- [Transactions](../adr/0001-transaction-module-ownership.md) save preparation
  and delivery start separately.
  [Typed adapters](../../UndoKit/Modules/HostAdaptation/HistorySessionOperation.swift)
  translate values on the handler’s actor. The host owns atomic effects and
  outcome receipts under [ADR 0003](../adr/0003-host-adaptation-module-ownership.md).
  V2 stages ordered Actions under the pending operation, then publishes the
  group and position together. Recovery looks up uncertain delivery by token
  and [finalizes staged acceptance](../../UndoKitTests/HistoryStagedRecoveryTests.swift)
  without redelivery. Rejection creates no Action and invalidates a rejected
  inverse target. Unresolved outcomes suspend that scope and leave queued
  Commands unexecuted.
- Under [ADR 0002](../adr/0002-retained-history-module-ownership.md),
  [consolidation](../../UndoKit/Modules/RetainedHistory/HistoryConsolidationStorage.swift)
  protects active plans, holds and structural partners.
  [Resource cleanup](../../UndoKit/Modules/Storage/HistoryResourceMaintenance.swift)
  refuses to run while an outcome is pending in any scope.
  [Migration](../../UndoKit/Modules/Storage/HistoryStoreMigration.swift)
  converts a snapshot, checks the replacement before publication and archives
  the original. Hosts coordinate files and pair receipts with the new store.

## Evidence

60 macOS Debug tests passed, including [0.2.0 migration](../../UndoKitTests/HistoryMigrationTests.swift),
[retention](../../UndoKitTests/HistoryRetentionTests.swift) and
[native names](../../UndoKitTests/HistorySessionActionNameTests.swift).

```sh
scripts/test-package.sh --jobs 3 --filter 'HistoryPersistenceFailureTests|HistoryRetentionTests|HistoryMigrationTests|HistoryApplicationSessionTests|HistoryPrerequisiteCancellationTests|HistorySessionActionNameTests|testSuspendedScopeDoesNotBlockAnotherScope'
```

Temporary probes used public engine calls and an in-memory host. Core Data
access injected damage and measured retained fields. The installed
Xcode 27.2 (27B52) and Swift 6.4.2 differ from the required toolchain, so
`ruby scripts/check-toolchain.rb` failed at the Xcode 27.1 check. This review
covered local behavior only. The migration tests use [separate fixtures written
by the released framework](../../scripts/migration/README.md). The four histories in the original
release seal have their own [baseline check](https://github.com/Folio-Suite/UndoKit/issues/76).
Crash, device and candidate qualification remain outside this review.
