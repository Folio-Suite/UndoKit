<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Direct SQLite versus staged Core Data

**Keep Core Data for UndoKit.** The three-table candidate established a lower latency target for edits, Undo and verified reopen on a physical iPhone. Its journal cost depended on field size, and finding resource owners became substantially slower. The next schema round keeps staged Actions, independent resource records and the whole-group safety check. [Raw timings, journal observations, source hashes and device runner](direct-sqlite-measurements.json) · [Recovery results and reproduction](checks/storage-parity.md)

## What the three tables buy

| | Staged Core Data | Direct SQLite |
|---|---:|---:|
| Logical history entities or tables | 11 | 3 |
| Declared model attributes or SQL columns | 107 | 29 |
| Physical tables, including framework metadata | 14 | 3 |
| Physical columns across those tables | 150 | 29 |
| Physical indexes, including uniqueness indexes | 13 | 5 |

The SQLite scope row holds document identity, generation, the next sequence and Undo/Redo position. Each operation stores its identity, fingerprint, stage and group links. Pruning removes the evidence and obsolete links while keeping the exact receipt and retry fingerprint. The evidence table holds prepared input or accepted effects, keyed by scope, sequence and role. Each group body encodes ordered member IDs and carries its own integrity digest. Payload family bytes, version, data, and each effect’s resource references live inside that body. A count of SQL columns alone omits those encoded fields. The host keeps its independent document and receipt store.

An accepted edit has four durable boundaries in both engines. The host commits its document and receipt after delivery starts. History then records the accepted effects and finally publishes the group and moves its pointers atomically. Both engines use the host’s existing receipt identities at reopen, including pruned identities. The candidate inspects a checkpointed file immutably. A nonempty WAL is replayed on a private copy during admission so a refused history and its sidecars remain byte-identical. The clean-reopen timings below cover the checkpointed path. These store, transaction, encoding, retention and opening paths take 920 lines of Swift, plus 102 lines of shared SQLite support and an 81-line benchmark adapter. [SQLite opening](Sources/Bakeoff/DirectOpening.swift) · [Transactions](Sources/Bakeoff/DirectTransactions.swift)

## Waiting on the iPhone

All pairs below are **staged Core Data / direct SQLite**. Latency entries show **median, p95** in milliseconds. One signed Release app ran both engines on the same physical iPhone 16 Pro Max. The phone stayed at nominal thermal state with Low Power Mode off. Six alternating pairs in each row produced 192 edits, 198 Undos and six fresh-process reopens per engine. With six reopens the nearest-rank p95 is the slowest observation.

| Groups | Field | Edit (median, p95) | Undo (median, p95) | Verified reopen (median, p95) |
|---:|---:|---:|---:|---:|
| 1,000 | 64 B | 2.61, 3.71 / 0.92, 1.65 | 2.66, 5.60 / 0.79, 1.12 | 34.66, 35.93 / 11.04, 11.28 |
| 1,000 | 2 KiB | 2.77, 3.69 / 0.89, 1.71 | 2.74, 4.88 / 0.86, 1.14 | 45.44, 46.52 / 22.44, 23.29 |
| 10,000 | 2 KiB | 3.03, 5.50 / 1.04, 1.42 | 3.05, 4.24 / 1.01, 1.73 | 241.10, 242.59 / 169.73, 184.09 |

## Writing on the iPhone

A separate reader pinned the history journal across 32 edits and 33 Undos on another copy of the seed. The edit and Undo columns are the median bytes for each phase divided by its operation count. Session totals include open and close. A positive change means SQLite wrote more.

| Groups | Field | KiB per edit | KiB per Undo | Whole session (MiB) | Change in session bytes |
|---:|---:|---:|---:|---:|---:|
| 1,000 | 64 B | 87.26 / 83.99 | 90.83 / 87.17 | 5.664 / 5.434 | -4.1% |
| 1,000 | 2 KiB | 103.79 / 108.57 | 106.19 / 112.78 | 6.680 / 7.025 | +5.2% |
| 10,000 | 2 KiB | 103.79 / 107.88 | 107.47 / 111.07 | 6.693 / 6.945 | +3.8% |

## Mac comparison

The arm64 Mac ran eight balanced pairs at each depth and field size. Each row has 256 edits, 264 Undos and 40 fresh-process reopens per engine. Edit and Undo latency include the ordinary document save and its receipt. The reopen timer runs from before opening the host through verified availability. The runner checks host value and receipt count after each operation, and exercises Redo and Undo after every reopen. Processes, fixture copies and checks run outside the respective timers. Closed history sizes include SQLite sidecars. Caches were uncontrolled.

| Groups | Field | Edit (median, p95 ms) | Undo (median, p95 ms) | Reopen (median, p95 ms) | Closed history (MiB) |
|---:|---:|---:|---:|---:|---:|
| 100 | 64 B | 1.56, 2.05 / 0.54, 0.72 | 1.71, 2.02 / 0.54, 0.72 | 13.51, 14.46 / 2.01, 2.11 | 0.35 / 0.25 |
| 100 | 2 KiB | 1.64, 2.45 / 0.62, 0.76 | 1.77, 2.48 / 0.60, 0.73 | 13.48, 15.09 / 2.08, 2.34 | 0.98 / 0.88 |
| 1,000 | 64 B | 1.70, 2.77 / 0.58, 0.80 | 1.84, 3.19 / 0.59, 0.94 | 16.64, 18.88 / 3.47, 3.93 | 1.32 / 1.27 |
| 1,000 | 2 KiB | 1.72, 2.79 / 0.65, 3.82 | 1.88, 4.14 / 0.62, 1.34 | 16.95, 21.09 / 3.60, 4.51 | 5.39 / 5.29 |
| 10,000 | 64 B | 1.59, 2.04 / 0.57, 0.74 | 1.73, 2.00 / 0.56, 0.68 | 40.95, 42.89 / 16.93, 17.94 | 11.14 / 11.46 |
| 10,000 | 2 KiB | 1.70, 2.03 / 0.62, 0.79 | 1.86, 2.12 / 0.63, 0.75 | 46.18, 47.98 / 18.15, 19.11 | 49.54 / 49.48 |

| Groups | Field | KiB per edit | KiB per Undo | Whole session (MiB) | Change in session bytes |
|---:|---:|---:|---:|---:|---:|
| 100 | 64 B | 82.10 / 82.36 | 88.52 / 87.54 | 5.43 / 5.39 | -0.7% |
| 100 | 2 KiB | 96.19 / 104.48 | 102.90 / 110.95 | 6.32 / 6.83 | +8.1% |
| 1,000 | 64 B | 89.27 / 86.38 | 91.81 / 88.64 | 5.80 / 5.55 | -4.3% |
| 1,000 | 2 KiB | 102.72 / 107.75 | 105.22 / 114.12 | 6.62 / 7.03 | +6.2% |
| 10,000 | 64 B | 87.89 / 86.00 | 92.90 / 89.73 | 5.80 / 5.59 | -3.6% |
| 10,000 | 2 KiB | 101.21 / 108.89 | 105.95 / 111.07 | 6.58 / 6.99 | +6.1% |

Each journal session contained 391 Core Data commit frames and 260 direct SQLite commit frames. Both use WAL. The direct writer uses SQLite synchronous FULL, and the Core Data arm retains its framework settings. Both use the same host code, payload values and fingerprint function. An independent SQL inspection compared every retained seed group’s two role payloads, versions and exact UTF-8 families across the two layouts. The bytes matched for all 22,200 groups.

SQLite journal traffic measures local I/O at the database layer. For example, on the 10,000-group, 2 KiB Mac seed a single edit changed 52 / 56 KiB of final history pages, and Undo changed 52 / 56 KiB. Neither that final-page count nor accumulated WAL bytes establish flash wear or live iCloud transfer volume. The choice here rests on waiting time. Verify the finalist on live iCloud before adoption.

## Pruning and resource lookup

Six alternating paired seeds used the same scale host, 900 single-member and 100 two-member commands, 100 branch-building Undos and two restorations. Both retained the displaced group with its compensation, preserved 115 Actions in 103 groups, and retired 999 groups in 16 bounded passes. Fresh processes verified 1,102 deliveries, 1,212 members and the expected final document value.

Median pruning took **307.0 / 13.0 ms**, with p95 **327.1 / 14.0 ms**. Closed databases occupied **2.72 / 2.82 MiB** after pruning, including SQLite free pages. The timed interval covers pruning only. The existing Core Data scale worker also exercises checkpoints and reconstruction outside that interval. The SQLite fixture pins the corresponding detail groups and verifies exact replay of an already-pruned command. [Pruning workload](checks/DirectPruningProbe.swift) · [Paired driver](direct_pruning.py)

The schema tradeoff shows up when a host asks whether a resource store still contains anything needed by history. Core Data can query resource references independently. SQLite currently reads and verifies every retained effect to discover its owners. Each measurement used a 2 KiB text fixture, asked about an unrelated resource store with an empty result, and ran three queries per process on four independent copies. Times exclude opening.

| Groups | Core Data median (ms) | SQLite median (ms) |
|---:|---:|---:|
| 100 | 0.062 | 2.215 |
| 1,000 | 0.065 | 21.731 |
| 10,000 | 0.057 | 230.818 |

The Core Data comparison should measure populated resource pages and the cost of maintaining their indexes, including pending and session-only owners. Full checkpoints, historical-state reconstruction, queued concurrent requests and native session integration remain to be implemented for the SQLite prototype. Its schema and performance measurements cover the transaction and retention paths exercised here.

## Recovery and the Core Data finding

The same host and process assertions ran on both engines. A crash after the host saved its receipt required an authoritative outcome or suspension. A crash after history saved accepted evidence recovered the whole group with receipt identities alone, no repeated delivery, and exact forward and reverse member order. Other cases exercised a different scope pruning while a resource was pinned, recording off, malformed evidence, exact pruned retries, remote file replacement during delivery, an interior receipt change with an unchanged tip, and two processes competing for the same writer. Both engines refused incompatible pending stores, including a genuine 0.2.0 fixture, while preserving the original files. The raw evidence distinguishes the shared process checks from the 181 Debug, 163 Release and 24 Durable Notes tests run against the staged package. [Parity evidence](checks/storage-parity-results.json)

An additional test damaged a **previously published** two-member group. Its edit had moved the host from 0 to 4 to 7. With one Action removed, its ordinal changed, or both ordinals swapped, the frozen Core Data reader returned an accepted Undo leaving the host at 4. SQLite refused the damaged group before calling the host. A separate Core Data guard checks the complete count, order, owning keys and unique member identities before delivery. The guarded build passed all 181 Debug tests and refused every tested committed-group fault, including altered inverse bytes. The timings above use the original staged baseline so they remain comparable to the previous experiment. The separate patch applies only to the prototype. [Guard patch](core-data-retained-group-check.patch)

Shipping an engine change still requires full contract coverage, a verified upgrade from 0.2.0, and live iCloud qualification. No host document format change was needed in this experiment.

## Reproduce

The timed source is `48af413` on the storage bake-off branch. Start on a Mac with Xcode and use a fresh directory.

```sh
out=$(mktemp -d)
bench=prototypes/storage-bakeoff
python3 "$bench/run.py" --direct-sqlite --scratch-path "$out/build" \
  --traffic-seeds "$out/seeds" --output "$out/timing.json"
python3 "$bench/run.py" --direct-sqlite --scratch-path "$out/build" \
  --build-only > "$out/workers.json"
for depth in 100 1000 10000; do
  for bytes in 64 2048; do
    seed="$out/seeds/$depth-$bytes"
    python3 "$bench/payload_io.py" --burst-edits 32 --depth "$depth" --payload-bytes "$bytes" \
      --worker-paths "$out/workers.json" --seeds "$seed" --output "$out/wal-$depth-$bytes.json"
    python3 "$bench/traffic.py" --depth "$depth" --payload-bytes "$bytes" \
      --worker-paths "$out/workers.json" --seeds "$seed" --output "$out/pages-$depth-$bytes.json"
  done
done
```

For mixed pruning, build the Release `ScaleProbe` product from the staged variant source under the build directory, in a separate scratch directory. Run `direct_pruning.py --staged-scale-probe PATH/ScaleProbe --worker-paths WORKERS.json --lookup-seeds SEEDS --output pruning.json`. The measurement record includes the signed app’s harness sources, how to run each mobile phase on a paired device, raw samples, toolchain versions and hashes. [Measurement record](direct-sqlite-measurements.json)
