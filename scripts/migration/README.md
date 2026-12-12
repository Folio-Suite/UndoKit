<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Qualifying the 0.2.0 migration

## Original release fixtures

The private October qualification record for [0.2.0 build 2](https://github.com/Folio-Suite/UndoKit/releases/tag/0.2.0)
hashes `BaselineFixtures.json`. That seal names four installed consumers. The
maintainer selected those histories for [#76](https://github.com/Folio-Suite/UndoKit/issues/76).
The [development counter](../../docs/history-compatibility.md#reproducible-development-baseline)
and the resource and Checkpoint cases below remain separate. No original
counter export was identified by the release seal.

Run on macOS with Xcode selected, the tagged Git commit available and the
published XCFramework ZIP downloaded. The release maintainer supplies a
trusted evidence directory outside Git. Keep the original qualification
record and seal together. Arrange copies from the four installations in seal
order as shown here. Preserve each directory's six files including empty ones.

```text
evidence/
  Qualification.json
  BaselineFixtures.json
  mac-shared/
  mac-embedded/
  mac-export/
  ipad-17.5/
```

Each route contains `History.sqlite`, its `-wal`, `-shm` and `.owner` siblings,
`HostState.json` and `ConsumerReport.json`.

```sh
python3 scripts/migration/check-020-baseline.py /path/to/UndoKit-0.2.0-build2.xcframework.zip /path/to/evidence
```

[The verifier](check-020-baseline.py) compares both records to the public
release identity, checks the seal digest in the private qualification record
and verifies all 24 file hashes and the published archive digest.
It compiles the [reader](Published020Reader.swift) with the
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
This checks the old reader. Testing a 1.0 candidate on copies remains
[#88](https://github.com/Folio-Suite/UndoKit/issues/88).

All 24 original files matched the seal before and after the check. The public
qualification summary binds the candidate, source, manifest and archive.
It omits the private evidence hashes, so keep the trusted qualification record
with the fixtures. A newly generated test store cannot prove continuity with
the release. Only verified copies enter the reader's temporary directory.

## Migration and recovery fixtures

Run the migration suite from the repository root on macOS with Xcode selected.

```sh
scripts/test-package.sh --filter HistoryMigration
scripts/test-package.sh -c release --filter HistoryMigration
```

The ten migration fixtures were written by the released 0.2.0 framework at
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
