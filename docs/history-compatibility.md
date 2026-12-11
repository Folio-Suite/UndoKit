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

The development model, `HistoryV2`, stores a whole undoable operation and its
ordered actions together. The framework ships the original `HistoryV1` reader
for histories written by 0.2.0. Three fetch indexes cover the operation receipt
scan, resource ownership and resource identity. The [storage comparison](../prototypes/storage-bakeoff/core-data-schema.md#covering-the-receipt-read)
records the reopen improvement and additional journal writes. An ordinary open
of a V1 history reports `migrationRequired`. Core Data automatic migration and inferred mapping are disabled.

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

The published `0.2.0` beta establishes the supported persisted-history baseline.
Patches preserve public source
compatibility and documented behavior; minor `0.x` releases may break source APIs
with explicit migration notes. Supported histories remain usable directly or
through supported structural migration, subject to host codecs and resources.

From `1.0.0`, breaking public APIs or persisted-history compatibility requires a
major release. Within a major release, supported old stores and callers continue
to work. Minor schema additions must be additive and non-critical: absence must
leave existing semantics, acceptance, and recovery intact. Older readers are not
promised access to newer stores.

A major release must provide a supported forward migration or documented staged
upgrade route for supported stores, including the qualified-preview-to-`1.0.0`
transition. Supported migration requires explicit host permission, a recoverable
original and a validated replacement. The host may grant permission under its
own upgrade policy.

There is no downgrade guarantee. Restoring an older application may require a
coherent pre-upgrade copy of both host state and history. A format mismatch never
authorizes clearing history or resetting a generation. Structural migration does
not rewrite opaque host payload meaning. Hosts retain required codecs, resources,
semantic validation, authoritative receipts, and recovery evidence. History-store
migration is not a distributed atomic transaction with host data.

## Verifying a 0.2.0 upgrade

The [release baseline check](../scripts/migration/README.md#original-release-fixtures)
reopens copies of the four histories sealed at 0.2.0 qualification with the
published reader. These preserve the original grouped edits and host receipts.

The migration suite starts from nine separate sealed histories created by the tagged
0.2.0 writer. It compares persistent receipts, grouped Undo and Redo, checkpoints,
holds and resource references after conversion. On macOS it also ends the
migrating process at four handoff boundaries and finishes each upgrade in a
fresh process. [Fixture provenance and reproduction](../scripts/migration/README.md)

A live iCloud Drive check transferred a newly created history and a migrated
0.2.0 history from Mac to iPhone and back. Each device verified document receipts
and refused a deliberately mismatched pair. [Live iCloud qualification](diagnostics/2026-12-11-history-v2-icloud.md)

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
[the public-behavior fixture generator](../UndoKitTests/HistoryOpeningCompatibilityTests.swift)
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
