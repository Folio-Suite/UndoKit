<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Production Core Data V1 and V2

At 10,000 retained groups on the Mac, the 10-entity V2 implementation completed a median edit in **1.37 ms**, down from **10.88 ms** for the 12-entity V1 store. Undo fell from **15.34 to 1.54 ms**, and a fresh reopen that checked the document’s full receipt set fell from **102.23 to 44.25 ms**. V2 had a lower median in all six paired repeats of each operation at both depths. The closed history grew about 6% while local journal writes fell 22–24%. [Raw samples, build identities and seed verification](production-pair-measurements.json)

## Mac latency

Each cell shows median / p95 in milliseconds. Host work is included. Each row has 192 edits, 198 Undos and 18 fresh-process reopens.

| Seed groups | Production store | Edit | Undo | Verified reopen |
| ---: | --- | ---: | ---: | ---: |
| 1,000 | V1 | 4.08 / 6.50 | 6.03 / 6.52 | 23.83 / 25.28 |
| 1,000 | V2 | 1.36 / 1.73 | 1.52 / 1.94 | 15.11 / 15.88 |
| 10,000 | V1 | 10.88 / 14.16 | 15.34 / 17.38 | 102.23 / 150.09 |
| 10,000 | V2 | 1.37 / 1.74 | 1.54 / 1.81 | 44.25 / 46.34 |

The 10,000-group median gains were 7.92× for edit, 9.95× for Undo and 2.31× for reopen. These compare the complete implementations. Earlier experiments isolated the effects of direct Undo/Redo pointers, staging effect writes and indexing receipts. [Pointer comparison](pointers.md) · [Staged effect writes](staged-actions.md) · [Schema and index experiments](core-data-schema.md)

## Mac storage and writes

Closed history is the median logical size after 32 edits and 33 Undos, including any history sidecars. Journal traffic comes from a separate 65-operation session on a fresh copy, with a reader holding the starting SQLite snapshot. Each WAL page frame counts one write of a 4 KiB database page, including repeated writes of the same page.

| Seed groups | Production store | Closed history (MiB) | Host document (MiB) | History WAL (MiB) | Page frames |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1,000 | V1 | 5.68 | 4.72 | 8.59 | 2,185 |
| 1,000 | V2 | 6.02 | 4.72 | 6.54 | 1,664 |
| 10,000 | V1 | 52.23 | 44.29 | 8.49 | 2,162 |
| 10,000 | V2 | 55.49 | 44.29 | 6.59 | 1,676 |

At 10,000 groups, V2 added 3.26 MiB to the closed history and wrote 1.91 MiB less journal data during the session. SQLite’s `dbstat` on the original V2 seed attributes 1.40 MiB to the receipt index and 5.60 MiB to the operation table. The original V1 transaction and group tables together occupied 4.21 MiB. The action table occupied 44.66 MiB in V1 and 45.59 MiB in V2. The WAL observation covers UndoKit’s local database. iCloud transfer volume depends on the document packaging and sync service.

## Physical iPhone

On the iPhone 16 Pro Max, at 10,000 groups with 2 KiB edits, V2 saved **13.99 ms per edit**, **18.03 ms per Undo**, and **121.95 ms per verified reopen**. Each of four alternating pairs favored V2 for all three latencies and for local journal writes. [Raw phone trials, binary identities and workload](landed-iphone-measurements.json)

| Measure | V1 | V2 | Change |
| --- | ---: | ---: | ---: |
| Median edit | 16.75 ms | 2.76 ms | 6.07× faster |
| Median Undo | 20.86 ms | 2.84 ms | 7.35× faster |
| Median verified reopen | 345.58 ms | 223.63 ms | 35.3% less time |
| History WAL for 32 edits and 33 Undos | 8.61 MiB | 6.71 MiB | 22.0% smaller |
| Closed history after the burst | 52.17 MiB | 55.45 MiB | 6.3% larger |

The signed Release workers ran on iOS 27.2.1 against the same starting production tree as the Mac and the landed V2 tree. Each store had 128 timed edits, 132 timed Undos and four fresh-process reopens. Edit p95 fell from 23.44 to 5.37 ms and Undo p95 from 23.18 to 3.69 ms. The four reopens ranged from 341.36 to 348.43 ms on V1 and 219.09 to 225.07 ms on V2. All 26 launches reported nominal thermal state and Low Power Mode off.

The phone’s closed size is the history database file after the burst. The WAL measurement comes from a separate burst with a reader pinning the starting snapshot. It measures local SQLite journal bytes. Wire traffic and physical flash writes were outside this measurement. [Reproduce the iPhone workload](landed-iphone-comparison.py)

## Mac method and reproduction

The workers were built in Release from `8b1a873` (V1) and `55e88c1` (V2) using identical workload sources and the public typed session API. Both ran on an arm64 Mac15,6 with 18 GiB of memory, macOS 27.2.1 and Xcode 27.2. Each store independently seeded an equal sequence of deterministic 2 KiB text replacements in a host SQLite document. Inspection verified the actual entity counts and V2’s two resource indexes and covering receipt index. A worker reopened a private copy of every seed and validated host receipts, value and position.

The six repeats at each depth alternated V1/V2 order. Each began from a fresh copy and performed 32 edits, then 33 Undos, crossing into the seed history. Three new processes per repeat independently opened that partially undone state in rotated order. Each verified its position, then redid and undid one action after the timer. Process launches, fixture copies and seeding were outside the timers. The OS cache was uncontrolled. The reported p95 is nearest-rank over the pooled calls, with 18 observations for each reopen p95. The benchmark covers one text-edit workload on one Mac. [Worker and measurement driver](production_pair.py)

Run from the repository root on macOS with Xcode and both revisions available locally.

```sh
scratch=$(mktemp -d)
python3 prototypes/storage-bakeoff/production_pair.py \
  --scratch-path "$scratch/build-and-seeds" \
  --output "$scratch/production-pair-measurements.json"
```
