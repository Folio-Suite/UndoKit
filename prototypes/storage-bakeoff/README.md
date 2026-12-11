<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit storage bake-off

The production comparison measures the original 12-entity Core Data store and the landed 10-entity store on the same edit, Undo and verified reopen workload. It also measures the closed history and the SQLite journal written over 65 operations. [V1 and V2 performance](production-pair.md)

The selected Core Data prototype uses a compact prepared manifest, staged Actions, independent resource records, and three fetch indexes. The paired Mac and iPhone results include resource-heavy writes, large-history reopen, and recovery qualification. [Core Data schema decision and benchmarks](core-data-schema.md)

UndoKit will keep Core Data. The three-table SQLite experiment supplies latency and write comparisons for staged Actions on a Mac and a physical iPhone, together with shared recovery tests. [Direct SQLite measurements and recovery findings](direct-sqlite.md)

The staged Action experiment writes accepted effects directly onto their retained Action rows. It compares edit, Undo and reopen on a Mac and an iPhone, measures journal writes, and interrupts a real writer between acceptance and finalization. [Staged Action results and recommendation](staged-actions.md)

The payload experiment asks when sharing or compressing accepted Undo and Redo payloads pays for its cost. Four stores ran the same edit, Undo, reopen, and pruning workloads. Separate controls varied reuse and measured the cost of trying to compress ciphertext. [Payload storage results and recommendation](payloads.md)

The previous experiment merges Transaction and Group into one durable operation. It compares speed and closed history size against the pointer and read-ahead baseline, including a separate workload with multi-member commands and pruning. [Merged operation measurements](operation.md)

The preceding experiment profiles verified reopen and compares five workers, including two Core Data variants that retain the Undo/Redo pointers. [Reopen profile and five-way measurements](reopen.md) · [Schema simplification opportunities](schema-notes.md)

The follow-up gives Core Data explicit Undo/Redo pointers, repeats all workloads across three stores, and estimates sync payload from changed database pages. [Three-way comparison and sync estimates](pointers.md)

Can a history of immutable edits with two durable Undo/Redo pointers make ordinary editing faster while the host keeps its own document store? This local Release experiment compares the shipping Core Data path from `53e9365` with a Swift prototype. The runnable experiment is at `40626e1`.

**The object store had lower median edit, Undo, and reopen times in every one of the 24 paired repeats.** With 10,000 retained groups and 2 KiB fields, edits fell from 12.10 to 0.38 ms, Undo from 16.28 to 0.39 ms, and verified reopen from 74.56 to 17.89 ms. Closed history occupied 52.26 versus 48.01 MiB. At the same depth with 64-byte fields, the footprint fell from 13.79 to 5.25 MiB. Neither design compresses the field values.

## Measurements

The first table reports median latency in milliseconds. Each pair lists **Core Data / object store**. Every row has 128 edit samples, 132 Undo samples and 20 fresh-process reopens per backend. Footprint is the median logical size of the closed history files, including SQLite sidecars, in MiB. The host document is accounted for separately in the raw data.

| Seed groups | Field | Edit (ms) | Undo (ms) | Reopen (ms) | History (MiB) |
|---:|---:|---:|---:|---:|---:|
| 100 | 64 B | 2.21 / 0.36 | 2.69 / 0.36 | 16.68 / 1.64 | 0.40 / 0.15 |
| 100 | 2 KiB | 3.15 / 0.50 | 3.44 / 0.49 | 20.40 / 1.77 | 1.04 / 0.84 |
| 1,000 | 64 B | 10.51 / 0.67 | 16.36 / 0.66 | 50.56 / 5.04 | 1.61 / 0.60 |
| 1,000 | 2 KiB | 4.76 / 0.36 | 6.69 / 0.35 | 27.29 / 3.23 | 5.68 / 5.13 |
| 10,000 | 64 B | 12.45 / 0.31 | 17.09 / 0.30 | 80.61 / 16.50 | 13.79 / 5.25 |
| 10,000 | 2 KiB | 12.10 / 0.38 | 16.28 / 0.39 | 74.56 / 17.89 | 52.26 / 48.01 |

The p95 values use nearest rank across all measured samples for that operation. For reopen this is the 19th of 20 observations. Edit timings include the first edit on a reopened session. The four paired repeats alternate which backend runs first. The host machine was in ordinary use, and OS caches were uncontrolled. Within-row comparisons are more informative than comparisons of different payload sizes.

### p95 latency

| Seed groups | Field | Edit (ms) | Undo (ms) | Reopen (ms) |
|---:|---:|---:|---:|---:|
| 100 | 64 B | 3.20 / 0.50 | 4.06 / 0.47 | 21.42 / 2.56 |
| 100 | 2 KiB | 11.74 / 1.87 | 8.19 / 1.11 | 26.58 / 5.21 |
| 1,000 | 64 B | 15.88 / 1.29 | 25.92 / 1.07 | 56.69 / 5.91 |
| 1,000 | 2 KiB | 8.79 / 0.54 | 7.64 / 0.52 | 29.94 / 3.56 |
| 10,000 | 64 B | 15.99 / 0.50 | 23.89 / 0.42 | 96.24 / 19.73 |
| 10,000 | 2 KiB | 20.09 / 0.54 | 18.81 / 0.56 | 120.78 / 19.11 |

## What the two stores did

- The Core Data adapter calls the shipped `HistorySessions` and typed `HistoryOperation` APIs. It waits for a ready session on open and an accepted result on each edit or inverse. Receipt validation on open is enabled, as in Durable Notes.
- The candidate uses SQLite tables for immutable objects, ordered delivery events, and one row of references. An accepted edit or inverse becomes a SHA-256-addressed object holding its member, before/after values and links. Undo and Redo read one object by hash, verify it, and move the stack pointers. A new edit clears forward availability. The object body contains both values, so an edit to a large field still pays to retain that field. The prototype uses Apple's SQLite and CryptoKit.
- Both use the same host code, single-field document, payload generator and edit fingerprint function. The external SQLite document saves the field and its token receipt in one transaction. Both history backends persist preparation, delivery start, observed acceptance, and finalization in four separate commits. Both compare the complete accepted-token set at reopen. All timed operations run serially through their normal entry points.
- The candidate's SQLite history uses WAL, synchronous FULL, and full sync at checkpoint. An untimed read of the production writer on this Mac found WAL, synchronous NORMAL, fullfsync off, checkpoint_fullfsync on and SQLite autocheckpoint off. Core Data schedules its own checkpoints. The separate host uses the same settings for both routes. These are implementation-level timings that include framework overhead and checkpoint behavior.

## Workload and safeguards

The Release build ran locally on an arm64 Mac with 18 GiB RAM, macOS 27.2.1 (26B131), Xcode 27.2 (27B52), and Swift 6.4.2. The corpus uses deterministic printable text with unique values of exactly 64 or 2,048 UTF-8 bytes. Each seed was created by submitting real edits with one member per Undo Group. Core Data retains a default availability window of 1,000 groups. At 10,000 groups the fixture exercises retained history beyond this window while asking both backends to traverse only recent groups.

Each repeat copies a closed seed. A new process opens it, makes 32 more edits, then undoes 33 groups, crossing back into the seed. The runner verifies the exact host value and receipt count after every operation outside the timer. Fresh processes reopen independent copies of that partially undone state. Reopen timing starts before the host database opens and ends with both availability flags read. On a clean reopen, the prototype reads both pointers and validates all accepted identities. It loads and hash-checks the target object on the first inverse. The runner exercises that work after the open timer by checking Redo and Undo against known values and receipt counts. Process startup, copying, seed construction, and these checks are outside the timers.

Both backends also passed two untimed controls.

- A process exited immediately after the host committed its value and receipt, before that receipt returned to the history backend. The next process recovered the accepted edit once, then successfully undid and redid it.
- Two copies of the same generation took independent edits to the same text. Both matching document/history pairs opened. Each backend refused the mixed pair and preserved the host value and receipt count.

## What this says about simplification

The first place to simplify is how UndoKit finds its position. An untimed SQL trace of a warmed Core Data session counted 22 history SELECTs for an edit and 28 for an Undo. With a 100-group seed the position query returned 102 groups once on edit and twice on Undo. With a 1,000-group seed it returned 1,000 groups at each of those calls. Both paths saved four semantic stages. The trace also showed six SQLite transaction pairs per operation in Core Data, two without history-row writes. The prototype already has the current pointers in memory and persists them with the finalized event. An Undo reads one immutable object by primary key. Reopen still scans all accepted identities in both stores. [Production position query](../../UndoKit/Modules/Storage/HistoryScopeStorage.swift) · [Prototype implementation](Sources/Bakeoff/ObjectHistory.swift)

The 1,000-group, 64-byte case showed visible run-to-run variation. Core Data median edit time ranged from 4.3 to 13.8 ms across the four runs. The candidate was faster in every pair. The experiment measures the combined effect of representation, direct SQL, and the smaller runtime. It cannot apportion the speedup between those choices.

The candidate uses three history tables and 207 lines for the history implementation, plus 102 lines of SQLite support shared with the host. The production model has 12 entities covering a broader contract, including checkpoints, holds, and retained resources. The candidate covers one writer, one scope, one generation and single-member groups. Multi-member atomicity, pruning, retained-state reconstruction, generation changes and compatibility with 0.2.0 stores remain open. A local process exit exercises process-crash recovery. Power loss and live iCloud file delivery remain untested. A cloud transfer would still need a coherent SQLite snapshot and a policy for resolving divergent document/history pairs.

**Design implication.** Make the current Undo/Redo position explicit and update it atomically with the accepted history entry. That idea is small enough to evaluate inside today's Core Data backend, and it leaves the application's document format alone. Before choosing a replacement for 1.0, compare that change with the prototype on atomic multi-member Undo, retention and reopening existing stores. Those behaviors determine how much of the apparent simplification survives.

## Reproduce

Use revision `40626e1` for the original two-store run. Use `8b1a873` for the final three-index experiment and its earlier controls. The runner applies each treatment to the pre-migration source at that revision. Run it from that checkout on macOS with Xcode installed.

```sh
python3 prototypes/storage-bakeoff/run.py --depths 100 1000 10000 --output /tmp/undokit-storage.json
```

Use `--smoke` for the small correctness run. The recorded run used one invocation for 100 and 1,000 groups and a second for 10,000 groups. The evidence includes raw timings, paired order, closed file sizes, source and executable hashes, toolchain details, and the untimed SQL trace summary. [Recorded measurements](measurements.json)
