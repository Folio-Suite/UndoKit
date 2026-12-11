<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Core Data schema for persistent Undo

**Keep Core Data. Carry the 10-entity model with three fetch indexes forward to migration and iCloud qualification.** It retains staged Actions, puts temporary ordered input on the operation, and drops a redundant resource UUID. On the physical iPhone the third index saved 118 ms on a verified 10,000-edit reopen. We chose that saving at a cost of 0.16 ms per edit and 26.6% more text-session journal traffic relative to the two-index variant. The two resource indexes and grouped reads made a resource page about 32 times faster than the guarded control. [Mac schema and raw timings](core-data-schema-measurements.json) · [Receipt-index measurements and safety results](receipt-index-measurements.json)

The host still owns its document and saves its accepted receipt in the same transaction as the edit. UndoKit verifies the complete set of accepted receipts on reopen, including retired identities. The experiment retains explicit Undo/Redo pointers and read-ahead of up to 64 MiB on the private inspection copy. The four durable boundaries remain preparation, delivery start, observed outcome and publication. [Compatibility contract](../../docs/history-compatibility.md) · [Earlier read-ahead comparison](reopen.md)

Joshua E. prompted this redesign by asking whether a simpler storage model could make persistent Undo faster.

## What goes on disk

| Build | Entities | Attributes | Relationships | Declared fetch indexes | Physical tables | Physical columns | Physical indexes |
|---|---:|---:|---:|---:|---:|---:|---:|
| Guarded Actions | 11 | 107 | 4 | 0 | 14 | 150 | 13 |
| Manifest and two resource indexes | 10 | 93 | 2 | 2 | 13 | 132 | 13 |
| Same, without resource UUID | 10 | 92 | 2 | 2 | 13 | 131 | 12 |
| Finalist, with covering receipt index | 10 | 92 | 2 | 3 | 13 | 131 | 13 |

The second build combines the prepared manifest and resource query changes. The third isolates removal of the redundant resource UUID. The fourth isolates the covering receipt index. All builds merge Transaction and Group into one operation. The control stores prepared command members individually. The compact builds store their ordered IDs and input payloads in a single checksummed binary attribute, bind it to the operation, and clear it at publication. Accepted Undo and Redo effects are staged once as Actions. Publishing the operation makes the entire group visible in one save. A pruned group keeps its receipt and retry fingerprint. Two resource owners pointing at the same object remain two independent rows with distinct Core Data object IDs.

The manifest introduces a 73-line Swift encoder and reader. Across the framework sources the lean build contains 9,115 Swift lines versus 9,123 in the guarded control, including comments and blank lines. Most of the simplification is the loss of a managed entity, two relationships, and separate payload-handling paths.

The remaining entities represent the physical store, scope, operation, Action, retired receipt, checkpoint, retention hold, gap, resource reference and pending cleanup. The two resource indexes serve separate access paths. One orders references by external store, object and version for paged counts. The other finds references by owner type and owner key when retiring Actions or checkpoints. Core Data now groups and counts a page in one fetch and batches owner lookups during pruning. The old resource UUID duplicated the identity already supplied by Core Data and its random uniqueness index generated substantial write traffic. [Compact preparation](core-data-prepared-manifest.patch) · [Resource queries](core-data-resource-fetch.patch) · [Removed UUID](core-data-resource-object-id.patch)

## Populated resource pages and pruning on Mac

Each trial created 64 checkpoints pinning 16,384 references across four external stores. Reading one store returns four pages of 64 distinct objects, including unversioned and versioned keys. Each object/version must have exactly 16 owners. Six trials exercised all six build orders. The checkpoint timer covers a single save with 256 references. A separate reader pinned the journal across all 64 saves. The mixed pruning fixture retired 999 groups in 16 passes, kept 103 groups and 115 Actions, and reopened with 1,102 deliveries and 1,212 members. Times and sizes are medians.

| Build | 64-object page (ms) | Save checkpoint (ms) | Checkpoint WAL (MiB) | Closed history (MiB) | Prune (ms) |
|---|---:|---:|---:|---:|---:|
| Guarded Actions | 48.73 | 5.21 | 28.67 | 4.17 | 299.58 |
| Manifest and two resource indexes | 0.42 | 6.25 | 41.50 | 6.97 | 119.63 |
| Same, without resource UUID | 0.39 | 3.60 | 17.91 | 5.60 | 117.48 |

The closed resource-heavy database pays for both lookup indexes. The journal and the closed file measure different costs. Query plans, checked against populated stores, show a covering index for object pages and an index search for owner keys. The reference plan scans the resource table. The application-facing page check verifies each key, version, count and cursor. [Page benchmark](resource_pages.py) · [Pruning benchmark](core_data_pruning.py)

## Edit, Undo and verified reopen on Mac

Each cell lists **guarded Actions / manifest with resource indexes / the same model without its resource UUID**. There were 192 edits, 198 Undos, 30 fresh-process reopens and six separately pinned journal bursts per build in each row. A burst contains 32 edits and 33 Undos. The timers use the normal host save and history API. Fresh reopen includes opening the document, checking receipt identities and reading availability. Every reopen was followed by a checked Redo and Undo. The raw file includes all latencies, p95s, orders and footprint samples. The OS and filesystem caches were uncontrolled.

| Existing groups | Field | Edit (ms) | Undo (ms) | Reopen (ms) | Burst WAL (MiB) | Closed history (MiB) |
|---:|---:|---:|---:|---:|---:|---:|
| 100 | 64 B | 1.60 / 1.28 / 1.31 | 1.78 / 1.43 / 1.44 | 12.73 / 12.76 / 12.59 | 5.64 / 4.08 / 4.11 | 0.38 / 0.37 / 0.37 |
| 100 | 2 KiB | 1.79 / 1.58 / 1.47 | 1.96 / 1.66 / 1.60 | 13.54 / 13.54 / 13.17 | 6.44 / 4.98 / 4.98 | 1.00 / 1.05 / 1.04 |
| 1,000 | 64 B | 1.65 / 1.29 / 1.31 | 1.77 / 1.44 / 1.44 | 15.06 / 15.00 / 15.10 | 5.89 / 4.38 / 4.30 | 1.51 / 1.52 / 1.51 |
| 1,000 | 2 KiB | 1.78 / 1.38 / 1.40 | 1.90 / 1.59 / 1.55 | 16.30 / 16.60 / 16.52 | 6.70 / 5.14 / 5.09 | 5.54 / 5.86 / 5.86 |
| 10,000 | 64 B | 2.28 / 1.51 / 1.54 | 2.23 / 1.77 / 1.74 | 48.27 / 49.63 / 49.66 | 5.86 / 4.36 / 4.26 | 12.85 / 13.03 / 13.04 |
| 10,000 | 2 KiB | 1.69 / 1.35 / 1.35 | 1.82 / 1.51 / 1.54 | 44.80 / 47.12 / 46.93 | 6.74 / 5.18 / 5.20 | 50.92 / 54.08 / 54.08 |

At 10,000 edits with 2 KiB fields the operation table occupied 2.45 / 5.60 / 5.60 MiB in the three closed seeds. Each compact seed had zero surviving prepared manifests. The receipt-index comparison below isolates another way to read those identities on the same lean schema.

## Physical iPhone

One iPhone 16 Pro Max ran signed Release builds. Each pair used six alternating trials. The table uses the final shared member validation on both builds. Each text case includes 192 edits, 198 Undos and six verified fresh-process reopens per build. With six reopens, p95 is the slowest observation.

| 2 KiB field | Edit median / p95 (ms) | Undo median / p95 (ms) | Reopen median / p95 (ms) | 32-edit / 33-Undo WAL (MiB) |
|---|---:|---:|---:|---:|
| 1,000, Guarded | 2.94 / 5.75 | 2.84 / 4.30 | 49.37 / 63.42 | 6.56 |
| 1,000, Lean | 2.52 / 4.30 | 2.46 / 3.73 | 58.46 / 60.82 | 5.17 |
| 10,000, Guarded | 3.06 / 5.52 | 3.07 / 5.04 | 280.85 / 284.49 | 6.78 |
| 10,000, Lean | 2.71 / 4.81 | 2.77 / 4.40 | 369.07 / 378.71 | 5.22 |

On the populated fixture the median 64-object page fell from 65.32 to 1.99 ms. Saving a checkpoint with 256 references fell from 4.76 to 2.88 ms. Journal bytes for 64 saves fell from 28.65 to 17.95 MiB, while the closed database grew from 4.19 to 5.59 MiB. Pruning 999 groups fell from 311.18 to 141.25 ms. All six reopened histories matched the expected member counts and receipts.

The earlier indexed-manifest run retained the separate resource UUID and predates the historical-material guard. It recorded 234 launches including the 64-byte and 2 KiB text cases, real pruning and fresh readback. The lean comparison recorded 196 launches. All reported trials ran at nominal thermal state with Low Power Mode off. [Raw iPhone trials, signed-build provenance and reproduction](core-data-iphone-measurements.json)

## Covering the receipt read

A five-column fetch index on scope, sequence, generation, command ID and stage serves the live receipt projection. It also lets the two pending-operation fetches test the stage in sequence order before loading any full operation rows. Retired receipts still receive their independent exact comparison. SQL tracing on the Mac and inspection of freshly created physical stores verified which index the query planner used. Only the Core Data model XML differs between these two builds. [Query plans and Mac index comparison](receipt-index-measurements.json)

Each cell lists **lean / lean plus the receipt index**. The two builds already include both resource indexes, grouped reads, read-ahead and the historical-material guard. The Mac ran six alternating pairs with three fresh reopens per pair. The iPhone ran six alternating pairs with one fresh reopen per pair. The median WAL covers the 65-operation burst.

| Platform | Groups at 2 KiB | Edit (ms) | Undo (ms) | Reopen (ms) | WAL (MiB) |
|---|---:|---:|---:|---:|---:|
| Mac | 1,000 | 1.34 / 1.33 | 1.49 / 1.51 | 16.34 / 15.64 | 5.15 / 6.51 |
| Mac | 10,000 | 1.35 / 1.41 | 1.53 / 1.57 | 46.65 / 42.94 | 5.26 / 6.66 |
| iPhone | 1,000 | 2.40 / 2.51 | 2.42 / 2.46 | 57.94 / 46.94 | 5.30 / 6.59 |
| iPhone | 10,000 | 2.72 / 2.88 | 2.80 / 2.90 | 371.92 / 253.60 | 5.21 / 6.60 |

At 10,000 groups the index saved 118.3 ms on median iPhone reopen. Its per-edit cost was 0.16 ms and the text workload produced 26.6% more journal bytes. The closed iPhone seed grew from 53.70 to 55.09 MiB. On the Mac, where the median reopen saving was 3.71 ms, a few first-repeat outliers affected the upper tail. The choice favors waiting time on mobile. Existing stores could cross-open in either direction and recover from a host commit. Opening a pre-index file with the new model left that file physically unindexed. A versioned migration must build and verify the intended indexes on its destination. [Index overlay](core-data-receipt-index.patch) · [Query audit](checks/receipt_index_queries.py)

The same signed indexed iPhone build pruned the 999 groups in 143.90 ms, read a verified resource page in 2.03 ms, and wrote 17.93 MiB of history WAL in the 64-checkpoint fixture. The corresponding two-index results in that paired run were 141.14 ms, 2.05 ms and 17.95 MiB. On the Mac the indexed build pruned the groups in 112.57 ms and read the resource page in 0.36 ms. Both layouts passed every fresh readback. Across all three phone comparisons, 602 launches passed and all five diagnostic apps and their histories were removed. [Mobile measurements](core-data-iphone-measurements.json) · [Mac measurements](receipt-index-measurements.json)

## Recovery and adoption

A process died across each of the preparation, host-save and observed-acceptance boundaries. Valid pending acceptance recovered once, using the host receipts it already supplied. Cases with a missing or altered member, reordered members, exchanged complete payload/digest pairs, or a mismatched document and history exercised refusal before unsafe delivery. The same member validation protects forward and reverse historical reconstruction. Tests also cover Recording Off, pruning during another scope's unresolved edit, shared resource counts, fenced cleanup, exact retries, and replacement at the save boundary. Both the lean model and the finalist with the receipt index passed 182 Debug tests, 164 Release tests and 24 Durable Notes tests. Their additional fresh-process recovery suites verified refusal against a genuine published 0.2.0 pending fixture with all original file hashes intact. [Recovery cases and reproduction](checks/core-data-recovery.md)

These changes are prototype overlays. Adoption in the shipping package requires a versioned migration that honors the published 0.2.0 baseline, preserves the original until the new store validates, and builds the indexes on upgraded histories. The tests already prove byte-preserving refusal on genuine incompatible 0.2.0 files. Live iCloud qualification still needs paired devices with coordinated document/history saves and divergent copies. Journal bytes measure local SQLite traffic. Actual iCloud bytes depend on the host's document packaging, coordinated save, and the transfer service.

## Reproduce

Run from a clean checkout on macOS with Xcode. Use new output and seed directories. The worker map selects the Release binaries for all subsequent diagnostics. The paired index runner and mobile raw files describe their own source revisions and order.

```sh
bake=prototypes/storage-bakeoff
scratch=$(mktemp -d)
python3 "$bake/run.py" --core-data-schema --scratch-path "$scratch/build" \
  --output "$scratch/timing.json" --traffic-seeds "$scratch/seeds"
python3 "$bake/run.py" --core-data-schema --scratch-path "$scratch/build" \
  --build-only > "$scratch/workers.json"
python3 "$bake/resource_pages.py" --worker-paths "$scratch/workers.json" --output "$scratch/pages.json"
python3 "$bake/core_data_pruning.py" --worker-paths "$scratch/workers.json" --output "$scratch/pruning.json"
python3 "$bake/payload_io.py" --worker-paths "$scratch/workers.json" --seeds "$scratch/seeds/10000-2048" \
  --depth 10000 --payload-bytes 2048 --burst-edits 32 --output "$scratch/writes.json"
python3 "$bake/run.py" --receipt-index --depths 10000 1000 --payload-bytes 2048 --edits 32 --repeats 6 --reopens 3 \
  --scratch-path "$scratch/build" --output "$scratch/index.json"
```
