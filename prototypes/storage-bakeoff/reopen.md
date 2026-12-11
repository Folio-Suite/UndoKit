<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Where does verified reopen spend its time?

**Keep the Undo/Redo pointers and carry the read-ahead prototype forward.** At 10,000 groups and 2 KiB per field, pointer Core Data reopened in **83.12 ms**. Adding a bounded read-ahead hint brought that to **46.83 ms**, saving 36.28 ms (43.7%). A maintained receipt index alone reached 74.82 ms. The object store reached 17.06 ms and remains the fastest on this workload. Read-ahead saved 33.15–37.61 ms across the ten paired repeat medians for the large case. At 100 groups the savings were smaller, 0.42–1.27 ms.

The read-ahead worker asks Darwin to start fetching up to the first 64 MiB of the completed private inspection copy. It opens a read-only file descriptor, issues `F_RDADVISE`, closes the descriptor, and proceeds with normal Core Data opening and exact validation even if the hint fails. The request is capped at the file’s length. The host integration and database model match those of the pointer worker. The hint is unconditional on the copying path in this prototype. A sparse multi-scope store, a larger file with relevant rows past 64 MiB, or a memory-constrained device could yield a different trade-off. [Read-ahead patch](core-data-read-ahead.patch)

## Five-way Release measurements

For the 10,000-group, 2 KiB case, all times are milliseconds. Each cell pairs the median with the nearest-rank p95.

| Worker | Edit median / p95 | Undo median / p95 | Reopen median / p95 |
|---|---:|---:|---:|
| Stock Core Data | 10.90 / 14.23 | 15.47 / 18.53 | 96.33 / 129.23 |
| Pointers | 1.67 / 4.75 | 1.89 / 2.66 | 83.12 / 112.92 |
| Pointers + index | 1.72 / 4.84 | 1.94 / 2.43 | 74.82 / 112.56 |
| Pointers + read-ahead | 1.68 / 4.67 | 1.91 / 2.32 | 46.83 / 55.86 |
| Object store | 0.34 / 0.53 | 0.35 / 0.42 | 17.06 / 20.14 |

Each row below gives the median verified reopen time in milliseconds for one workload.

| Seed / field | Stock Core Data | Pointers | Pointers + index | Pointers + read-ahead | Object store |
|---|---:|---:|---:|---:|---:|
| 100 / 64 B | 13.37 | 12.69 | 12.72 | 12.27 | 1.69 |
| 100 / 2 KiB | 14.25 | 13.57 | 13.12 | 12.30 | 1.67 |
| 1,000 / 64 B | 24.27 | 20.40 | 19.08 | 17.06 | 3.17 |
| 1,000 / 2 KiB | 23.92 | 20.24 | 19.12 | 15.90 | 3.19 |
| 10,000 / 64 B | 75.22 | 62.07 | 53.66 | 41.10 | 15.71 |
| 10,000 / 2 KiB | 96.33 | 83.12 | 74.82 | 46.83 | 17.06 |

Edit and Undo medians, in milliseconds. Each cell lists **edit / Undo**.

| Seed / field | Stock Core Data | Pointers | Pointers + index | Pointers + read-ahead | Object store |
|---|---:|---:|---:|---:|---:|
| 100 / 64 B | 1.95 / 2.44 | 1.50 / 1.74 | 1.52 / 1.77 | 1.49 / 1.74 | 0.26 / 0.25 |
| 100 / 2 KiB | 2.02 / 2.51 | 1.59 / 1.85 | 1.62 / 1.84 | 1.56 / 1.81 | 0.30 / 0.31 |
| 1,000 / 64 B | 4.69 / 6.88 | 1.71 / 1.99 | 1.88 / 2.21 | 1.71 / 1.98 | 0.29 / 0.29 |
| 1,000 / 2 KiB | 4.32 / 6.55 | 1.67 / 1.94 | 1.74 / 1.96 | 1.76 / 1.98 | 0.34 / 0.34 |
| 10,000 / 64 B | 10.47 / 14.85 | 1.55 / 1.80 | 1.60 / 1.82 | 1.56 / 1.80 | 0.29 / 0.28 |
| 10,000 / 2 KiB | 10.90 / 15.47 | 1.67 / 1.89 | 1.72 / 1.94 | 1.68 / 1.91 | 0.34 / 0.35 |

Ten paired repeats balanced worker position and immediate predecessor. Each worker made 32 edits, undid 33 groups, then reopened in five fresh processes on independent copies per repeat. Each case has 320 edit, 330 Undo, and 50 reopen observations per worker. The runner verified every host value and receipt count. It also checked the next Redo and Undo after each timed reopen. The independent host uses the same SQLite code in all workers. Every timed history, including the maintained index, grew through ordinary edits. The object store is a single-scope, single-member prototype. The machine was an arm64 Mac with 18 GiB RAM, macOS 27.2.1, Xcode 27.2, Swift 6.4.2. OS caches were uncontrolled. The figures measure local ready-to-Undo latency.

## What reopen reads

An existing document opens an independent host store and takes a private inspection copy of its history. The read-only inspection checks the scope, generation and each receipt before the writable session opens. Finalized and retired accepted commands require a matching host receipt. Delivery-started and unresolved commands can already have a host receipt when recovery begins. The validator consumes the corresponding host identity and rejects any receipts left over. Two histories with the same final edit can therefore be distinguished by an earlier edit. [Receipt comparison](../../UndoKit/Modules/Storage/HistoryHostReceipts.swift) · [Inspection path](../../UndoKit/Modules/Storage/HistoryStoreStorage.swift)

The previous **107.28 ms** was an end-to-end median from a separate run. We replayed the same 10,000-group, 2 KiB workload and added disjoint timers from before host opening to the first read of both availability flags. Sixteen fresh processes with timing probes and sixteen without probes opened independent copies of a partially undone history containing **10,065** receipts. Process launch and copying the outer benchmark fixture were outside the clock. UndoKit's own inspection copy was inside it. The pointer-only median came to **82.59 ms** without instrumentation and **82.18 ms** with instrumentation. The timings below describe that replay. [Profile instrumentation](reopen-profile.patch)

| Median stage, ms | Pointers | Pointers + index | Pointers + read-ahead |
|---|---:|---:|---:|
| Open the host database | 1.23 | 1.01 | 1.00 |
| Copy the history for inspection, including any read-ahead hint | 1.11 | 1.48 | 2.27 |
| Open the read-only Core Data container | 6.17 | 8.58 | 7.92 |
| Enumerate the host’s receipts | 8.90 | 9.34 | 8.94 |
| Fetch 10,065 current receipt identities and stages | 45.49 | 38.62 | 5.04 |
| Decode and compare those identities | 11.68 | 12.52 | 11.86 |
| Fetch retired receipt identities (empty here) | 0.10 | 0.18 | 0.10 |
| Open the writable container | 1.48 | 1.73 | 1.50 |
| Fetch pending commands, first / second pass | 1.60 / 0.73 | 1.02 / 0.53 | 1.63 / 0.75 |
| **Whole instrumented reopen** | **82.18** | **79.17** | **45.68** |

The three receipt operations accounted for about 66 ms in the pointer-only profile. On the identical input with read-ahead, the dominant fetch dropped from **45.49 to 5.04 ms**. Issuing the hint and copying took 2.27 ms together. Host enumeration and the exact identity comparison still took about 9 and 12 ms respectively. The remaining intervals include registration, scope access, releasing the inspection, publishing state and reading availability. Per-stage medians need not add to the end-to-end median. The raw evidence contains every interval for each run.

## Why an index looked faster in the first diagnostic

The index contains scope, generation, stage, sequence and command ID. SQLite can satisfy the existing Core Data projection from those keys. The prototype adds seven lines to the model. The Swift validator, host callbacks, document format and save boundaries match the pointer-only worker. [Model patch](core-data-reopen.patch)

On a finished history, adding the index in one bulk operation brought median reopen down from 81.52 to 40.06 ms across ten pairs. Growing the index through ordinary edits produced a different physical layout. In the bulk-built index, **303 of 315** consecutive leaf-page pairs were adjacent in database-file order. In the incrementally maintained index, **zero of 346** were adjacent. The same Core Data SQL, bind types and covering query plan projected 10,065 rows in both. One SQL trace measured 6.0 ms for the bulk-built index and 50.3 ms for the incrementally maintained index. Those single-query diagnostics are separate from the application timings. The maintained index occupied 1.41 MiB on the profiled history.

A second experiment held all receipt rows and the host file fixed. Rebuilding the equivalent index in bulk on a disposable copy of the *same indexed history* reduced verified reopen from 79.30 to 45.77 ms. On separate copies of the same pointer-only history, mapping up to 64 MiB of SQLite pages gave 86.21 ms, the ordinary worker took 89.70 ms, and issuing the sequential read-ahead hint gave 49.49 ms. Each worker had ten fresh-process observations in balanced order. This localized the bigger gain to reading the scattered pages. Packing an index after the edits would also incur maintenance work outside the reopen timer.

## Correctness and compatibility

Each worker had to refuse a mixed pair of forks and both kinds of one-sided mismatch (a missing or an extra receipt). The runner also replaced a middle command ID on the host and then, in a separate copy, on the history side. Both copies preserved the original count, last receipt, generation and document value. Each refusal had to report the receipt-specific error and preserve the host value and count. Each worker also recovered an edit exactly once after a process exit immediately following host commit, and traversed the expected branch after Undo, editing and reopen. [Runner](run.py) · [Worker assertions](Sources/Bakeoff/Probe.swift)

An existing pointer-only fixture opened successfully with the new model but kept its original indexes. The stock fixture, whose model source matches the 0.2.0 tag, was refused during read-only inspection because it lacks the pointer model. Its history and host files retained their original checksums. A release adopting these pointers will need a tested migration from 0.2.0. A release adopting the index will also need to verify its creation on upgraded stores. Apple excludes fetch indexes from an entity's version hash. [Compatibility policy](../../docs/history-compatibility.md) · [Apple fetch index documentation](https://developer.apple.com/documentation/coredata/nsentitydescription/indexes)

Both new Core Data variants passed all 157 package tests in Release, including the opt-in scale and reopen test.

## Write and sync costs

These are median changed or added 4 KiB database pages, expressed in KiB, from three closed before/after pairs per operation. Each worker used its own ordinary 10,000-edit, 2 KiB seed. Page splits and UUID placement vary between seeds.

| Changed KiB | Stock Core Data | Pointers | Pointers + index | Pointers + read-ahead | Object store | Host, separately |
|---|---:|---:|---:|---:|---:|---:|
| One edit | 52 | 64 | 60 | 56 | 40 | 16 |
| First Undo | 52 | 60 | 64 | 60 | 52 | 16 |
| Open and close | 8 | 8 | 8 | 8 | 0 | 0 |

Opening independent copies of the very same pointer seed with and without read-ahead produced byte-identical final history and host databases. The hint operates on the temporary copy, so it needs no additional durable sync metadata. In a whole-file replacement scenario, an edit transferred as a complete history file would represent 52.25 MiB for pointers and 52.27 MiB for read-ahead, before the separate host file. The provider’s batching, chunking, compression, and handling of live journals determine actual traffic. This run measured local file differences. [Estimator](traffic.py)

## Implications for the schema

The object store still has a 29.78 ms median reopen advantage over the read-ahead variant at 10,000 groups and 2 KiB per field. The next schema prototype should combine the Transaction and Group into one compact operation record with stable receipt identity and separately retained action detail. A finalized, single-member edit currently occupies a Transaction, a Group and an Action. Retry and crash recovery need the operation identity after action detail is pruned. Atomic multi-member Undo needs independent member identities and order. Test that smaller representation with those behaviors.

A second, measurable target is shared payload storage. On the closed pointer seed, 9,999 later inverse payloads matched the preceding forward payload byte for byte. They account for **20.65 MiB** of repeated encoded data in a **52.24 MiB** history. Deduplication savings will depend on payload reuse, index space and retention. A smaller first cut is removing two unused Action attributes duplicating the transaction key and kind, worth 0.76 MiB of logical data on the seed. These opportunities leave host document storage under the host’s control. [Schema inspection and design constraints](schema-notes.md)

## Reproduce

Revision `4e21089` on `codex/storage-bakeoff` builds all five Release workers on macOS. Choose a new directory for the closed seeds.

```sh
python3 prototypes/storage-bakeoff/run.py --smoke --output /tmp/undo-smoke.json
python3 prototypes/storage-bakeoff/run.py --output /tmp/undo-five.json --traffic-seeds /tmp/undo-five-seeds
python3 prototypes/storage-bakeoff/run.py --build-only > /tmp/undo-workers.json
python3 prototypes/storage-bakeoff/traffic.py \
  --stock-bin "$(plutil -extract core raw -o - /tmp/undo-workers.json)" \
  --pointer-bin "$(plutil -extract pointers raw -o - /tmp/undo-workers.json)" \
  --reopen-bin "$(plutil -extract reopen raw -o - /tmp/undo-workers.json)" \
  --read-ahead-bin "$(plutil -extract readAhead raw -o - /tmp/undo-workers.json)" \
  --seeds /tmp/undo-five-seeds --output /tmp/undo-traffic.json
```

The phase timers are a separate build against the probe at `3b60dea`. From the experimental checkout, export that revision into a temporary directory and layer the pointer patch, the phase timers and the variant under inspection. Omit the final patch for the original pointer profile. Substitute `core-data-reopen.patch` for the indexed profile.

```sh
patches="$PWD/prototypes/storage-bakeoff"
profile_root=$(mktemp -d)
git archive 3b60dea | tar -x -C "$profile_root"
(
  cd "$profile_root"
  git apply --no-index "$patches/core-data-pointers.patch"
  git apply --no-index "$patches/reopen-profile.patch"
  git apply --no-index "$patches/core-data-read-ahead.patch"
)
swift build --package-path "$profile_root/prototypes/storage-bakeoff" --scratch-path "$profile_root/build" -c release --product Bakeoff
bin_dir=$(swift build --package-path "$profile_root/prototypes/storage-bakeoff" --scratch-path "$profile_root/build" -c release --show-bin-path)
cp -R /tmp/undo-five-seeds/pointers "$profile_root/partial"
"$bin_dir/Bakeoff" core measure "$profile_root/partial" 10000 32 2048
cp -R "$profile_root/partial" "$profile_root/reopen"
"$bin_dir/Bakeoff" core reopen "$profile_root/reopen" 10000 32 2048
```

Use the matching indexed seed for the indexed worker. Each measured reopen needs a fresh partial copy because the worker checks Redo and Undo after the timer. The recorded evidence includes every five-worker sample, order, executable and model hash, disjoint profile interval, and closed-file traffic observation. [Measurements and diagnostics](reopen-measurements.json)
