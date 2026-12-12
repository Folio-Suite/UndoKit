# Retained history, checkpoints and resources

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Browsing retained History does not move ordinary Undo/Redo position.

## Read narrowly

Get both capabilities from ``HistorySession/advanced``. Give a browser only
``HistoryReading`` and give the policy owner ``HistoryRetentionManaging``. Start
with `historyPage(after:limit:)` or `checkpoints(after:limit:)` and continue from
the last sequence. Use `readIdentity()` to check generation and committed version
when browsing across possible writes. Fetch a checkpoint's state or a group's
presentation payload only when you need it. A new edit after Undo can retire
ordinary Redo eligibility while retaining the displaced continuation's History.

### Reconstruct a state without moving Undo

To reconstruct a Historical State, start a ``HistoryRecoveryPlan`` from a stored
Checkpoint or from coherent current domain state that the host has captured.
Supply host evidence that effects can reconstruct the transitions. Follow the
plan's `nextCursor` in order and fetch only the member material named by each step.
Release the plan on completion, failure, or abandonment. Decode and validate an
isolated state with the required resources. To adopt the result in the live model,
submit a new Command carrying its restoration origin.

## Protect what recovery needs

A Checkpoint references host-confirmed coherent state. Use a state hold to protect
its dependencies, or a detail hold for an interval of accepted groups. An active
Recovery Plan temporarily protects what its reconstruction needs. Preserve the
host codecs and resources that retained states, active plans, or pending work
reference. A ``HistoryObjectReference`` identifies an object or version in a
host-owned Retention Store.

Consolidate eligible detail through a host-confirmed Checkpoint using
`consolidateHistory(through:policy:)`. Review `hasMore` and `targetUnmet` after each
bounded pass. Ordinary Undo depth counts whole groups. Holds, active plans, ordinary
Undo depth, and current state can keep material beyond the policy target.

### Release unused objects

For destructive resource cleanup, page `requiredObjects(in:after:limit:)` inside
`withRequiredObjects(in:cleanup:)`. It fences history writes across the physical
store while you check references from every scope. Account for objects still needed
by the live document and commit the deletion in the host datastore. Make cleanup
safe to retry if the host commit succeeds and clearing the cleanup marker fails.

## Recording and continuity

Use `setRecording(_:baseline:resources:)` at a settled boundary. The first accepted
edit with recording off creates a gap in durable Undo. The open session can still
undo its temporary effects. Turn recording back on with a coherent host baseline
and its resources to establish a new Checkpoint. Earlier retained states can still
be read with the appropriate codecs and resources.

### Replace a history generation

`clearHistory(adopting:resources:)` establishes a new History Generation from a
host-confirmed baseline. Reattach native editors and obtain new typed handles after
a generation change. If reconciliation cannot establish an outcome, first determine
current domain state independently. An explicit `resetUnresolvedHistory` copies the
entire history store to quarantine before replacing that scope's generation.

## Topics

### Browse a scope

- ``HistorySessionAdvanced``
- ``HistoryReading``
- ``HistoryEntry``
- ``HistoryReadIdentity``

### Reconstruct a state

- ``HistoryRecoveryPlan``
- ``HistoryRecoveryPage``
- ``HistoryRecoveryStep``
- ``HistoryRecoveryMaterial``

### Protect and consolidate history

- ``HistoryRetentionManaging``
- ``HistoryCheckpoint``
- ``HistoryRetentionHold``
- ``HistoryRetentionPolicy``
- ``HistoryConsolidationResult``

### Manage recording and resources

- ``HistoryRecordingMode``
- ``HistoryObjectReference``
- ``HistoryStore``

## See Also

- <doc:RecoveryAndStorage>
