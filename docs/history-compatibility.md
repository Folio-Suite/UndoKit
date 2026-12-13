<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# History compatibility and safe opening

The authoritative compatibility policy is the [issue #6 resolution](https://github.com/Folio-Suite/UndoKit/issues/6#issuecomment-6104176471).
The [issue #8 resolution](https://github.com/Folio-Suite/UndoKit/issues/8#issuecomment-6104499789)
defines qualification evidence. This implementation supplies opening safeguards
and a reproducible development recipe. It does not seal or qualify a release.

## Opening supported stores

`HistoryStore.open` requires an explicit mode and the host's stable working identity.

| Mode/access | Behavior |
| --- | --- |
| `.create`, `.readWrite` | Creates a new registered store; refuses an existing file. |
| `.existing`, `.readWrite` | Validates the model and durable identity on an isolated copy before loading the original writable store. Owns the exclusive writer lock. |
| `.existing`, `.readOnly` | Validates compatibility and identity, then inspects a committed snapshot captured at opening. Never changes original database, journals, shared-memory sidecar, or owner file. Reopen to see later commits. |
| `.independentCopy(sourceWorkingIdentity:)`, `.readWrite` | Validates source identity and scope bindings before adopting a coherent copy for different host data. Receives a new physical store identity. The host must pair it with corresponding host state/resources. |
| `.independentCopy`, `.readOnly` | Refuses adoption because adoption changes durable identity. |

Missing existing history reports `missingHistory`; it never creates a replacement
or parent directory. Invalid SQLite content reports `corruptHistory`. Unsupported
models, including incompatible newer models, report `compatibility`. Published
V1 histories report `migrationRequired`. A wrong
working identity reports `identityConflict`. Unavailable files report
`unavailableStore`. A read-only flag is not evidence of format compatibility.

An inspection capture includes the database and any WAL or rollback journal;
committed pages can reside in the WAL. It excludes original shared-memory lock
state. Local writers cannot save during the synchronous MainActor capture.
Writable preflight holds the owner lock. Read-only opening can inspect a local
writer's committed state without taking its exclusive lock. The host must quiesce
cross-process writers and coordinate external moves/replacement during capture.
Artifact identity, byte count, modification time and change time are checked
across capture; detected concurrent changes refuse with `busy` so the host can
retry. This guard does not replace the host's file-coordination obligation.

Inspection files live in a private temporary directory and are removed on failed
opening, explicit close, or session disposal. Opening requires temporary space
for the database and journals; lack of space refuses opening and preserves source
history. This is a bounded safety tradeoff, not a claim of zero-copy opening or
performance qualification at large workloads. Writable access begins only after
model/identity validation. Hosts must explicitly close sessions.

## Migration and continuity promises

HistoryV2 stores a whole operation with its ordered actions. Three indexes
cover receipts, resource ownership and resource identity. The [storage comparison](https://github.com/Folio-Suite/UndoKit/blob/74005f8529a68d235c6bfc1592e3a70b29d1aa41/prototypes/storage-bakeoff/core-data-schema.md#covering-the-receipt-read)
records the tradeoff between faster reopen and additional journal writes.

The framework includes the HistoryV1 model for histories written by 0.2.0.
An ordinary open of V1 reports `migrationRequired`. Only the host can
authorize migration. Automatic migration and inferred mapping are disabled.

Close the document's history writer and coordinate the complete history family,
destination and host document across file presenters. Call
`try await HistoryStore.migrate(from: oldURL, to: newURL, workingIdentity: id)`
with a fresh destination. UndoKit converts a private snapshot, reopens and checks
the replacement, then publishes it atomically. It archives the original database
and any WAL, shared memory or rollback journal together, byte-for-byte, in a
sibling directory named after the original file with `.retired` appended. Only
then does it remove those files from their active paths. Leave the archive paired
with the corresponding pre-upgrade document if you need to restore the old app.
Allow room for the source snapshot and converted history during migration, and
for the retired original until cleanup.

Retry an interrupted handoff with the same paths and working identity. The
replacement carries the fingerprints of its source. UndoKit refuses unrelated
destinations, existing unrelated archives and changed source data. After success,
open the new history with the document's existing receipts before resuming edits.
The host continues to own its document format, file coordination and choice of
active history URL. Unknown formats, including unsupported experimental models,
remain untouched. If a legacy payload already disagrees with the checksum stored
by 0.2.0, migration refuses it and leaves the original active.

### When to delete a `.retired` archive

For an original file named `History.sqlite`, UndoKit creates a sibling folder
named `History.sqlite.retired`. Keep the whole folder while migration is in
progress or awaiting a retry. It contains the pre-upgrade history. To return to
that point with 0.2.0, restore a copy of its contents together with the matching
pre-upgrade host document and resources. Later edits exist only in the newer
document and history. The migration tests exercised this restore with the
published 0.2.0 framework. [Rollback verification](../scripts/migration/README.md)

The host can remove this specific folder once migration has returned
successfully, a normal session has reopened the new history with the document's
receipts, and the host has durably switched to that history URL for future opens.
Keep the archive longer if you still want the rollback point. Once it is gone,
open the new history directly on subsequent launches. Retrying the migration
uses the archive to verify the handoff.

Remove the **entire archive folder** under the host's usual document file
coordination. In iCloud Drive, that deletion syncs to other devices. Confirm the
upgraded document is usable wherever the old copy is still needed, or preserve
a separate copy of the matched pre-upgrade document and history first.

## Compatibility guarantees

Supported histories start with `0.2.0`. Within 1.x, existing callers and
supported histories must continue to work. Minor schema additions must
preserve the meaning, acceptance and recovery of older data even when new
fields are absent. See the [support policy](support.md) for release scope.

A breaking change requires a major release and a supported forward migration
or staged upgrade path. This includes the upgrade from the beta. Keep the
original recoverable and validate its replacement. A format mismatch never
authorizes clearing history or resetting a generation.

Older readers may refuse newer stores. Restore the matched pre-upgrade
copy to downgrade. UndoKit migrates the structure of history independently
of the document. The host still supplies the original codecs, resources,
semantic validation, authoritative receipts and recovery evidence.

## Verifying a 0.2.0 upgrade

The Swift migration suite runs on disposable copies of the
[four original installations](../UndoKitTests/Fixtures/baseline-0.2.0).
It checks the two-member edit, its receipts and grouped Undo and Redo
across conversion and reopen. The separate
[ten migration fixtures](../UndoKitTests/Fixtures/migration-0.2.0)
exercise multiple scopes, checkpoints, holds, resources, interruption,
recovery and long histories. On macOS a child process exits at four
handoff boundaries and a fresh process finishes the upgrade.

The [migration guide](../scripts/migration/README.md) also describes how
to reopen the original installations with the published 0.2.0 reader.
Use the [release policy](release-qualification.md#installed-history-compatibility-evidence)
when adding a new baseline.

A live iCloud Drive check transferred a newly created history and a migrated
0.2.0 history from Mac to iPhone and back. Each device verified document receipts
and refused a deliberately mismatched pair. [iCloud Drive handoff evidence](diagnostics/2026-12-11-history-v2-icloud.md)

In a separate test, both devices published divergent edits from the same base.
iCloud briefly supplied one device's note with the other's history. UndoKit
suspended opening before delivering an edit. During resolution the iPhone also
observed a mixed pair while iCloud reported zero unresolved versions. Check the
document's receipts when reopening after a provider update, even when the
provider says the conflict is resolved. Both devices ultimately reopened the
complete branch chosen by the host. [Conflict and resolution evidence](diagnostics/2026-12-11-history-v2-icloud-conflict.md)

## Reproducible development baseline

[The recipe](../UndoKitTests/Fixtures/preview-baseline.json),
[its resource](../UndoKitTests/Fixtures/preview-resource-v1.txt), and
[the public-behavior fixture generator](../UndoKitTests/PersistenceIntegration/HistoryOpeningCompatibilityTests.swift)
retain fixed working/scope/command/member/checkpoint/resource identities, literal
expected state and chronology, codec requirements, the unchanged model-source
checksum, and the recipe's introduction source revision. The fixture host stores
state and authoritative effect receipts in one atomic JSON replacement. Its
codec is version 1 of `preview.counter.set`, canonical UTF-8 signed decimal
integers; `counter-description` version `v1` requires the named resource file.

The deterministic workload applies a two-member group setting 4 then 11,
checkpoints 11, sets 7, undoes to 11, and redoes to 7. It captures history, host
state/receipts and the resource under the coordinated-copy admission fence.
Close/reopen verifies literal chronology, retained resource references, the
checkpoint, isolated reconstruction to 7 and final host state. Structural IDs
and timestamps generated by UndoKit and SQLite layout may differ between runs;
reproducibility means the same scenario and independently expected behavior,
not byte-identical generated SQLite databases.

Run the focused evidence:

```sh
scripts/test-package.sh --filter HistoryOpeningCompatibilityTests
```

Export a concrete matched pair to an **absent** destination:

```sh
UNDOKIT_BASELINE_OUTPUT=/tmp/undokit-preview-baseline \
  scripts/test-package.sh \
  --filter testPreviewBaselineRecipeRetainsPairedHistoryStateCodecsAndResources
```

The export contains `History.sqlite`, `host-state.json`, `recipe.json` and the
resource. If sidecars exist after Core Data closes, retain them too; do not discard
journals by copying only the database. The introduction revision in the recipe
is provenance, not the final candidate identity.

At candidate qualification, retain the concrete matched pair generated by the
exact candidate alongside a seal recording source commit/clean status, artifact
checksums, compiled model identity, codec/resource requirements, OS, architecture,
toolchain, setup, command, actual test result and limitations. Hash all paired
files and the recipe. Preserve the sealed pair for later readers or supported
migration tests; regenerating it with a future version does not establish old
store continuity. Final sealing and hardware/platform qualification remain later
gates. The current fixture cannot prove compatibility with any future release.
