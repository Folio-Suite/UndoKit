<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Qualifying the 0.2.0 migration

## Original release fixtures

The [four installed histories](../../UndoKitTests/Fixtures/baseline-0.2.0/)
came from the synthetic consumer used to qualify
[0.2.0 build 2](https://github.com/Folio-Suite/UndoKit/releases/tag/0.2.0).
Each LZFSE archive is a binary property list mapping five filenames to
their original bytes. It includes `History.sqlite`, its `-wal`, `-shm`
and `.owner` siblings (including empty files), and `HostState.json`.
The [public manifest](../../UndoKitTests/Fixtures/baseline-0.2.0/baseline-provenance.json)
identifies the release and gives SHA-256 hashes for each archive and file.
At import, all 24 original files matched the release seal. The 20 files
needed for replay were checked byte for byte. The four installation reports
and original path-bearing records are excluded. The public qualification
summary identifies the build. It does not independently attest to these
fixture hashes.

Run the migration tests below with the current checkout. They require no
download or private evidence. To separately reproduce the historical reader
check, use macOS with Xcode selected, the `0.2.0` Git commit available and
the published XCFramework ZIP.

```sh
python3 scripts/migration/check-020-baseline.py /path/to/UndoKit-0.2.0-build2.xcframework.zip
```

The [verifier](check-020-baseline.py) checks the manifest, fixture bytes
and published ZIP against their digests. It compiles the
[reader](Published020Reader.swift) with the
[tagged consumer's host and lease](https://github.com/Folio-Suite/UndoKit/blob/8d3ab774379413e9f330ce198aa27cb91eb4b74b/scripts/consumer/HostFixture.swift)
and links the ZIP's Mac framework. It uses the bundled Core Data model, the
original working and scope identities, `consumer-state` JSON String codecs and
UTF-8 receipt effects. No external host resources are required. Each process
opens a fresh disposable copy in `.existing` mode. The reader never creates a
replacement history.

| Original installation | Writer OS | Mac 0.2.0 readback on 2026-12-11 |
| --- | --- | --- |
| Shared framework | macOS 27.0.1 (26A434) | Passed |
| Embedded framework | macOS 27.0.1 (26A434) | Passed |
| Exported app | macOS 27.0.1 (26A434) | Passed |
| iPad simulator | iPadOS 17.5 (21F79) | Passed |

Each opened at `alpha-beta` with Undo available, Redo unavailable and three
matching two-member receipts for Command, Undo and Redo. A single Undo restored
the empty string. Redo returned to `alpha-beta` with five deliveries, five
receipts and ten members. Each session closed. The reader ran on arm64
macOS 27.2.1 (26B131) with Xcode 27.2 (27B52) and Swift 6.4.2.
This checks the old reader. Release qualification also exercises the
candidate binary on disposable copies. See the
[qualification policy](../../docs/release-qualification.md).

## Migration and recovery fixtures

Run the migration suite from the repository root on macOS with Xcode selected.

```sh
scripts/test-package.sh --filter HistoryMigration
scripts/test-package.sh -c release --filter HistoryMigration
```

Ten additional migration fixtures were written by the released 0.2.0 framework at
`8d3ab774379413e9f330ce198aa27cb91eb4b74b`. Each fixture contains the original
SQLite files, host receipts and resources. The settled fixture also contains
snapshots recorded through the released API. The tests verify SHA-256 hashes
before opening any fixture. The seals include every archived file and the exact
writer sources, library and compiled model. [Fixture provenance](../../UndoKitTests/Fixtures/migration-0.2.0/provenance.json)

The settled case covers two scopes, pruning, checkpoints, holds, shared resources
and a multi-action Undo and Redo. Eight cases cover interruption
at preparation, delivery or acceptance/rejection, unresolved host evidence,
settled cancellation and Recording Off.

The [linear fixture](../../UndoKitTests/Fixtures/migration-0.2.0/linear-provenance.json)
uses a separate writer and seal so the original nine archives remain reproducible.
Its 130 accepted edits and two Undos cross the 128-record conversion boundary.
The test verifies both sides of the saved Undo position after migration and reopen.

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
python3 scripts/migration/generate-020-fixtures.py --linear /tmp/undokit-linear-020-fixture
```

The generator runs the pinned release's own host and framework, interrupts
the writer at durable save boundaries, and inspects SQLite only on copies.
New receipts contain real timestamps and generated identities, so an
independent run produces its own hashes.
