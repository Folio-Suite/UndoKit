<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Qualifying the 0.2.0 migration

Run the migration suite from the repository root on macOS with Xcode selected.

```sh
scripts/test-package.sh --filter HistoryMigration
scripts/test-package.sh -c release --filter HistoryMigration
```

The nine checked-in fixtures were written by the released 0.2.0 framework at
`8d3ab774379413e9f330ce198aa27cb91eb4b74b`. Each fixture contains the original
SQLite files, host receipts and resources. The settled fixture also contains
snapshots recorded through the released API. The tests verify SHA-256 hashes
before opening any fixture. The seals include every archived file and the exact
writer sources, library and compiled model. [Fixture provenance](../../UndoKitTests/Fixtures/migration-0.2.0/provenance.json)

The settled case covers two scopes, pruning, checkpoints, holds, shared resources
and a multi-action Undo and Redo. The remaining eight cases cover interruption
at preparation, delivery or acceptance/rejection, unresolved host evidence,
settled cancellation and Recording Off.

On macOS a child process exits during conversion, immediately before publication,
after publication and partway through retirement. A fresh process reads the
published history before retrying. The harness compares the archived SQLite
family with the released writer's exact bytes and confirms that a second
completed handoff preserves the destination bytes. The public API has no
process-termination switch.

An independent rollback check reopened a copy of the retired settled archive
with the 0.2.0 framework and its matching original host document. Both scope
snapshots and all 14 resource references matched. Grouped Redo set the value
to 93, and grouped Undo returned it to 15 with exactly two host deliveries.
These values also appear in the migrated-store assertions.

To generate an independent set, use an empty directory on a Mac with the
`0.2.0` Git tag, Swift and Xcode's command-line tools installed.

```sh
python3 scripts/migration/generate-020-fixtures.py /tmp/undokit-fresh-020-fixtures
```

The generator runs the pinned release's own host and framework, interrupts
the writer at durable save boundaries, and inspects SQLite only on copies.
New receipts contain real timestamps and generated identities, so an
independent run produces its own hashes.
