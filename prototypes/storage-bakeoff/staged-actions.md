<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Write accepted effects once

Use staged Actions as the Core Data baseline for the next engine comparison. Writing each accepted effect once saved 0.89 MiB per 65-operation session on a physical iPhone with 2 KiB fields. It adds 20 net lines to finalization, keeps the host contract and adds no schema fields. Adoption for existing documents still requires a 0.2.0 migration and qualification with live iCloud. [Prototype patch](core-data-staged-actions.patch) · [Raw measurements, checks and reproduction details](staged-actions-measurements.json)

## Where the second write went

The control was the merged-operation Core Data prototype with Undo/Redo pointers, read-ahead, inline payloads and the corrected pruning fetch. Both layouts still persist four stages. For a group with recording enabled, the change affects the last two.

| Durable stage | Inline control | Staged Actions |
|---|---|---|
| Prepare | Save the operation and ordered delivery inputs | Same |
| Start delivery | Mark the delivery started before invoking the host | Same |
| Observe acceptance | Save the host’s accepted Undo/Redo effects on the input Members and pin resources | Insert the final Action rows with those effects and pin resources. Their pending parent keeps them hidden |
| Finalize | Copy the effects to Actions, delete inputs and publish the group and pointers | Validate all staged Actions, delete inputs and publish the group and pointers in one save |

The candidate checks count, ownership, member identity, order, kind and both payload digests before publishing. Both layouts retain the recording-off recovery path and its receipt. Both have 11 entities, 107 attributes and four relationships. The candidate stamps a distinct Core Data model hash so that each reader can recognize its pending format. Identical bytes belonging to different Actions still occupy separate slots.

SQL traces across all six workloads showed one fewer UPDATE and two extra SELECTs per edit and Undo. Both still issued six SQLite commits per operation, four containing writes to the history stages. Interrupted-store snapshots confirmed that the candidate populated both effect roles only on the Actions. On finalization their primary keys, bytes, digests and optimistic-locking versions stayed identical. [Process probe](staged_recovery.py)

## Physical iPhone

The Release builds ran on one iPhone 16 Pro Max, iOS 27.2.1, with nominal thermal state and Low Power Mode off. Table entries are medians, **inline / staged**. Timed calls used ordinary sessions. Separate processes measured the history write-ahead log (WAL) with an open reader preventing a checkpoint from discarding frames.

| Groups | Field | Edit (ms) | Undo (ms) | Verified reopen (ms) | Edit WAL (KiB) | Undo WAL (KiB) |
|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 64 B | 2.31 / 2.35 | 2.42 / 2.47 | 35.0 / 36.6 | 92.6 / 88.5 | 92.6 / 88.5 |
| 1,000 | 2 KiB | 2.49 / 2.55 | 2.52 / 2.53 | 48.7 / 44.9 | 120.7 / 104.6 | 120.7 / 108.7 |
| 10,000 | 2 KiB | 2.84 / 2.85 | 2.81 / 2.90 | 242.3 / 247.5 | 136.8 / 120.7 | 136.8 / 120.7 |

Each 1,000-group case had 192 edits and 198 Undos per layout. The 10,000-group case had 64 edits and 66 Undos. Every case had six fresh verified reopens and six independent WAL observations for each single-operation type. The six deep reopens used independent copies from two measured histories. Each single-operation WAL includes open, the operation and close. At 10,000 groups and 2 KiB, closed history databases were 49.53 / 49.52 MiB. Latency differences varied by operation and depth.

The phone also ran six matched pairs per field size starting at 1,000 groups, with a reader pinning the journal across an entire session. Staging wrote fewer bytes in all 12 pairs. The middle columns isolate the 32 edits and the 33 Undos. Opening added 8,272 bytes per session and closing added zero. Each column reports its own median. Reductions are calculated from the two session medians.

| Field | 32 edits (MiB) | 33 Undos (MiB) | Entire session (MiB) | Session reduction |
|---:|---:|---:|---:|---:|
| 64 B | 2.849 / 2.739 | 3.145 / 2.968 | 6.014 / 5.725 | 4.8% |
| 2 KiB | 3.629 / 3.244 | 3.923 / 3.405 | 7.540 / 6.648 | 11.8% |

## Mac timing, size and journal

The Release comparison used eight alternating paired repeats per case on an arm64 Mac with 18 GiB of RAM, macOS 27.2.1 and Xcode 27.2. Each layout made 256 edits, 264 Undos and 40 verified fresh-process reopens per case. Both workers used the same host, enumerated its existing receipts at open, and verified the host value and receipts after each operation. Copies, process launches and assertions were outside the timers. OS and filesystem cache state were uncontrolled.

The timing columns give median and nearest-rank p95 in milliseconds for **inline / staged**. Closed history includes SQLite sidecars and excludes the host document.

| Groups | Field | Edit (median, p95) | Undo (median, p95) | Reopen (median, p95) | Closed MiB |
|---:|---:|---:|---:|---:|---:|
| 100 | 64 B | 1.55, 1.95 / 1.55, 1.85 | 1.69, 2.07 / 1.71, 2.26 | 12.35, 14.05 / 12.39, 13.65 | 0.35 / 0.35 |
| 100 | 2 KiB | 1.70, 6.02 / 1.76, 9.32 | 1.82, 2.82 / 1.87, 3.55 | 13.24, 17.85 / 12.99, 24.36 | 0.98 / 0.98 |
| 1,000 | 64 B | 1.52, 1.81 / 1.56, 1.84 | 1.68, 2.00 / 1.72, 2.06 | 15.67, 17.35 / 15.80, 16.37 | 1.32 / 1.32 |
| 1,000 | 2 KiB | 1.69, 3.80 / 1.67, 2.02 | 1.78, 2.06 / 1.79, 2.19 | 16.40, 18.20 / 16.37, 17.03 | 5.39 / 5.39 |
| 10,000 | 64 B | 1.55, 1.89 / 1.60, 1.89 | 1.72, 1.98 / 1.76, 2.00 | 40.70, 43.23 / 40.66, 41.58 | 11.14 / 11.12 |
| 10,000 | 2 KiB | 1.65, 1.97 / 1.68, 2.10 | 1.80, 2.18 / 1.83, 2.03 | 46.99, 51.14 / 46.23, 58.57 | 49.55 / 49.56 |

Staging reduced WAL bytes in every one of the 18 matched Mac sessions. Each session did 32 edits and 33 Undos on a fresh seed copy and accumulated 391 SQLite commit frames. Median session bytes by field size show how much of the saving survives when repeatedly writing to the same store.

| Groups | 64 B WAL (MiB) | Reduction | 2 KiB WAL (MiB) | Reduction |
|---:|---:|---:|---:|---:|
| 100 | 5.705 / 5.426 | 4.9% | 7.379 / 6.346 | 14.0% |
| 1,000 | 5.917 / 5.697 | 3.7% | 7.721 / 6.676 | 13.5% |
| 10,000 | 5.980 / 5.831 | 2.5% | 7.725 / 6.754 | 12.6% |

At 10,000 groups and 2 KiB, an edit changed 52 KiB of final history pages for both layouts. Undo changed 60 / 52 KiB. Some smaller workloads changed more final pages with staging. A provider replacing the entire closed history file for one such edit would send about 49.2 MiB with either layout, before compression and protocol overhead. The WAL counts cover SQLite journal traffic. Physical flash writes and actual iCloud transfers need separate instrumentation. Use live iCloud for the finalist and measure both engines if transfers decide the result.

## Recovery, compatibility and pruning

- A child process exited immediately after committing accepted evidence for a two-member edit. A fresh process paired the store using the host’s existing receipt identities while the effect lookup was unavailable. Recovery made zero outcome lookups and zero redeliveries, returned the original receipt on retry and preserved the host file byte-for-byte. Undo then visited 4 and 0 in reverse member order. Redo visited 4 and 7 in forward order.
- While the group was pending, history listing and recovery planning hid it and pruning in another scope preserved its pinned resource. With acceptance evidence missing, recovery waited for the full host outcome. Rejected and unresolved commands exposed no Actions. Recording-off retained the receipt without publishing history.
- Six on-disk alterations exercised a missing Action, a bad ordinal, the wrong member, the wrong owner, altered inverse bytes and an invalid forward digest. Repeated reconciliation kept the group suspended and hidden, preserved host bytes and retained the resource pins.
- Each worker refused the other layout’s interrupted store and left every file byte-identical. Both also refused a genuine interrupted 0.2.0 store with 82,432 bytes in its WAL. The tagged writer subsequently recovered its original receipt and completed Undo and Redo. Shipping support for existing 0.2.0 documents still requires a tested migration and rollback path.
- Six paired mixed-group pruning runs started with 900 single-member and 100 two-member commands. Both layouts retired 999 groups, preserved 999 receipts and retained 115 Actions. Fresh workers verified the host value, 1,102 deliveries, 1,212 members and Undo availability. Median pruning took 294.7 / 295.6 ms (p95 315.7 / 320.8 ms). Closed databases occupied 2.94 / 3.01 MiB including free pages.
- The three shared recovery regressions passed against the inline control before candidate qualification. The staged package passed all 181 Debug and 163 Release tests, including the bounded scale workload. Both layouts passed all 24 Durable Notes tests, including remote replacement during delivery and mixed histories with equal document values. Both Release workers passed the seven independent recovery, receipt mismatch and branching controls. [Shared recovery tests](staged-recovery-checks.patch) · [Staged integrity tests](staged-integrity-checks.patch)

## Reproduce

Run from the repository root on a Mac with Xcode. Use a fresh scratch directory. The timed implementation and benchmark sources were recorded at `59d2699`. The raw record includes patch order, executable and compiled model hashes, raw nanosecond and byte observations, and the device harness sources.

```sh
out=$(mktemp -d)
bench=prototypes/storage-bakeoff
python3 "$bench/run.py" --staged-actions --scratch-path "$out/build" \
  --traffic-seeds "$out/seeds" --output "$out/timing.json"
python3 "$bench/run.py" --staged-actions --scratch-path "$out/build" \
  --build-only > "$out/workers.json"
for groups in 100 1000 10000; do
  for bytes in 64 2048; do
    case_id="$groups-$bytes"
    python3 "$bench/payload_io.py" --burst-edits 32 \
      --depth "$groups" --payload-bytes "$bytes" --worker-paths "$out/workers.json" \
      --seeds "$out/seeds/$case_id" --output "$out/io-$case_id.json"
    python3 "$bench/traffic.py" --depth "$groups" --payload-bytes "$bytes" \
      --worker-paths "$out/workers.json" --seeds "$out/seeds/$case_id" \
      --output "$out/pages-$case_id.json"
  done
done
```

For recovery qualification, archive the base revision into two disposable source directories and apply each layout’s ordered patches from `qualification.source` in the raw record. Run its listed `swift test` commands. Pass the resulting Debug products directories to `staged_recovery.py --inline-products … --staged-products … --output …`. The record also includes the mixed-pruning driver, the published 0.2.0 probe adaptation, and instructions for the paired physical-device run.
