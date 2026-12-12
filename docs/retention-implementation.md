<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Retention implementation

Use `HistorySession.advanced` to expose `HistoryReading` to browsers and
`HistoryRetentionManaging` to policy owners. Browse states and detail protected
by the same owner that coordinates mutations. See
[retention policy](history-retention-contract.md) and
[Retained history, checkpoints and resources](../UndoKit/UndoKit.docc/RetainedHistoryAndResources.md).

## Bounded maintenance

Each consolidation pass removes up to `maxReadPage` groups and checkpoints
combined. Removal and its resource-reference updates commit together. Repeat
while `hasMore` is true, scheduling or cancelling between passes. Checkpoint
and group protection may leave the advisory target unmet. Verify current
performance using the [production scale protocol](production-scale.md).

## Host-owned resource cleanup

A `HistoryObjectReference` identifies a host-owned Retention Store by UUID, an
object by 1 to 512 UTF-8 bytes, and optionally a version by 1 to 256 UTF-8 bytes.
Use nil for unversioned objects. Keep referenced object versions available
while history or recovery requires them.

`requiredObjects(in:after:limit:)` pages distinct identities and durable
reference counts across the physical store. Ordinary pages are committed
snapshots. For deletion, read the pages inside
`withRequiredObjects(in:cleanup:)`, which fences admissions across the store
and refuses unresolved transactions. Also account for objects needed by
current host content or other physical history stores.

Commit deletions in the host datastore and make the callback safe to retry.
UndoKit clears the durable cleanup marker after the host callback succeeds.
Callback failure or a failed final history save can leave the marker pending.
The callback may read required-object pages while the fence is held. Schedule
history mutations and other maintenance after it returns.

## Source navigation

`UndoKit/Interface/Advanced/RetainedHistory/` defines reading, recovery and
retention APIs. `UndoKit/Modules/RetainedHistory/` coordinates checkpoint, hold,
plan and consolidation policy. Physical-store resource maintenance lives in
`UndoKit/Modules/Storage/`.
