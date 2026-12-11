<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# One durable operation per Command

Merging Transaction and Group cut median Undo latency by **6–11%** across the six workloads. At 10,000 groups, verified reopen stayed within half a millisecond of the pointer and read-ahead baseline. With 2 KiB fields the merged history occupied **49.55 MiB**, saving **3.07 MiB (5.8%)** in the closed history. With 64-byte fields the saving was **21.6%**. These sizes include the history’s closed SQLite sidecars and exclude the independent host document.

## Release bake-off

All six workers ran in the same comparison. At 10,000 retained groups and 2 KiB fields, each timing cell gives the median and the nearest-rank p95 in milliseconds.

| Worker | Edit median / p95, ms | Undo median / p95, ms | Verified reopen median / p95, ms | Closed history, MiB |
|---|---:|---:|---:|---:|
| Stock Core Data | 10.98 / 15.00 | 15.66 / 18.36 | 99.68 / 258.91 | 52.21 |
| Pointers | 1.79 / 5.27 | 1.93 / 2.85 | 86.90 / 271.77 | 52.63 |
| Pointers + receipt index | 1.74 / 5.10 | 1.95 / 2.38 | 76.54 / 361.15 | 53.98 |
| Pointers + read-ahead | 1.76 / 4.88 | 1.92 / 2.66 | 47.88 / 67.99 | 52.62 |
| Merged operation + pointers + read-ahead | 1.62 / 1.95 | 1.78 / 2.19 | 47.42 / 126.73 | 49.55 |
| Git-inspired object store | 0.35 / 0.57 | 0.35 / 0.42 | 17.29 / 18.54 | 48.04 |

Each cell below lists **pointers + read-ahead / merged operation with the same pointers and read-ahead**. The size is the median after the measured edits and Undos, once each worker process closed its history.

| Original groups / field | Edit, ms | Undo, ms | Reopen, ms | Closed history, MiB | Space saved |
|---|---:|---:|---:|---:|---:|
| 100 / 64 B | 1.71 / 1.68 | 2.02 / 1.80 | 15.72 / 14.57 | 0.41 / 0.35 | 15.2% |
| 100 / 2 KiB | 1.58 / 1.58 | 1.85 / 1.74 | 13.78 / 13.75 | 1.04 / 0.98 | 6.0% |
| 1,000 / 64 B | 1.60 / 1.55 | 1.86 / 1.71 | 16.09 / 15.89 | 1.65 / 1.32 | 19.7% |
| 1,000 / 2 KiB | 1.76 / 1.76 | 2.01 / 1.87 | 17.16 / 17.29 | 5.72 / 5.40 | 5.7% |
| 10,000 / 64 B | 1.60 / 1.62 | 1.83 / 1.71 | 41.71 / 41.99 | 14.20 / 11.13 | 21.6% |
| 10,000 / 2 KiB | 1.76 / 1.62 | 1.92 / 1.78 | 47.88 / 47.42 | 52.62 / 49.55 | 5.8% |

In the 10,000-group, 2 KiB case, the merged worker had the lower repeat median in 6/6 pairs for edit, 6/6 for Undo, and 4/6 for reopen. On this largest case, the median changed by -8.5% for edit, -7.5% for Undo and -1.0% for reopen. All workers shared the host implementation and effect encoding. The matrix measures one member per group. Multi-member acceptance, rejection and recovery were exercised separately.

Reopen medians differed by less than half a millisecond at 10,000 groups for either payload size. The largest case had a longer tail in the main run. Two of the 30 merged reopens took 127 and 230 ms, putting its nearest-rank p95 at 126.73 ms versus 67.99 ms for the baseline. A separate check alternated the two workers across 30 fresh copies each. Baseline and merged medians were 46.93 and 46.72 ms, with p95 of 49.65 and 51.12 ms. Both runs put the median near 47 ms. The tail varied across runs.

The scope and command ID form the same unique pair in both versions of the merge. The final model puts command ID first. In the first six-way run, with scope first, verified reopen took **53.04 ms** against **46.49 ms** for the pointer and read-ahead baseline at 10,000 groups and 2 KiB. In ten paired reopens of the same history, changing the physical index order lowered the median from **59.98 to 48.46 ms**. Core Data’s SQL trace shows why. Scope first made SQLite follow UUID order to validate every receipt in the scope. Command first lets it scan the table sequentially and still use the index for individual commands. All timing fixtures used one scope. The test suite also checks correctness when two scopes reuse a command ID. Relative opening cost with many scopes sharing one file remains unmeasured. [Index order in the final model](core-data-command-first.patch)

The Git-inspired worker remains the quickest here. Its measured contract covers a single-member group in one scope. We exercised multi-member Undo and pruning on the two Core Data variants below. [Object store experiment](README.md)

## What changed on disk

A prepared Command creates one operation row uniquely keyed by scope and command ID. Finalization keeps that row and its presentation data, attaches the ordered Actions, and moves the scope’s Undo/Redo pointers in the same save. Only finalized accepted rows appear in retained group queries. An inverse still has its own command ID and points to its original group. The patch retains the original delivery and recovery boundaries. Pruning writes the small retired receipt, releases the Action detail and deletes the merged row in the same save.

The two prior entities had 38 attribute declarations between them. The merged entity has 24 and one scoped uniqueness constraint. Across the 19 affected library Swift files the prototype removes a net 39 lines, mainly from finalization and paired-row lookups. Ordered Action rows and both encoded payloads per Action remain in the model, so this trial isolates the operation merge from payload deduplication. The host keeps its existing document and receipt format. [Core Data prototype](core-data-operation.patch)

The 10,000-edit seed had 10,000 Transaction rows and 10,000 Group rows in the baseline. The candidate had 10,000 Operation rows. Both retained 10,000 Actions, with zero prepared Member rows left. These allocations come from SQLite’s `dbstat` on the closed **seed before the extra 32 edits and 33 Undos**.

| Allocated in separately closed seed | Pointers + read-ahead, MiB | Merged operation, MiB |
|---|---:|---:|
| Transaction + Group, or merged Operation, including indexes | 6.38 | 3.34 |
| Actions, including indexes | 45.70 | 45.68 |
| Entire SQLite history file | 52.25 | 49.20 |

A separate SQL trace warmed the 10,000-edit seed with one edit, then traced one more edit and one Undo through the public API. The counts include the framework’s transaction boundaries.

| Traced call | Baseline SELECT / INSERT / UPDATE / DELETE / COMMIT | Merged SELECT / INSERT / UPDATE / DELETE / COMMIT |
|---|---:|---:|
| Edit | 18 / 4 / 10 / 1 / 6 | 17 / 3 / 9 / 1 / 6 |
| Undo | 24 / 4 / 11 / 1 / 6 | 21 / 3 / 10 / 1 / 6 |

## Atomic Undo and receipt integrity

Both Core Data variants reversed a two-member command in reverse member order and redid it in original order, preserving both member IDs and the links to the original group. Host rejection preserved the complete host value and invalidated inverse availability across reopen. Four Debug save interruptions covered persistence of observed acceptance, accepted finalization, observed rejection and rejected finalization. The reopened host and history agreed without applying a partial or duplicate inverse.

The pruning test removed two accepted groups behind a retained tip through the public consolidation API. A matched session replayed the original pruned receipt exactly, preserved an earlier rejection and exposed only the retained tip in its history. The same file refused a missing earlier receipt, a different command at the same earlier sequence, and a spurious receipt for a rejected command. The substituted set preserved the count, sequence numbers and tip. The refused opens preserved both the host and history files. [Focused regression checks](operation-checks.patch)

Both variants passed all four focused Debug controls and all 160 Release package tests, including the opt-in scale and reopen check. The final merged reader opened its own format. It refused the stock, pointer and earlier merged formats while preserving each history and host file. A release adopting this model still needs a tested migration from the published 0.2.0 storage baseline.

## Mixed groups and pruning

We also ran the existing scale workload in four paired Release runs with seeds 11, 17, 23 and 29. Each worker submitted 1,000 commands, including 100 two-member commands, built a divergent branch, reconstructed retained states, then pruned 999 eligible groups. A fresh process verified the protected states and resources, host value, 1,102 deliveries and 1,212 applied members. The medians below summarize the four independent runs. This lower-level workload uses a different host than the main verified-reopen benchmark.

| Mixed workload | Pointers + read-ahead | Merged operation |
|---|---:|---:|
| Build history including divergent Undo | 1.811 s | 1.718 s |
| Prune 999 groups | 0.668 s | 0.540 s |
| Closed history file after pruning | 3.32 MiB | 2.93 MiB |

To reproduce a mixed run with the existing worker, build the `ScaleProbe` product in Release in each patched source tree. Run `ScaleProbe create STORE CREATE_REPORT 1000 11`, then `ScaleProbe reopen STORE REOPEN_REPORT` as a new process, using unused paths for the store and each report. The other three seeds follow the same procedure.

The pruning stage took 19.3% less time. The closed history file after pruning was 11.6% smaller. SQLite can reuse free pages within a file, so the byte count describes the actual closed file after this workload. [Scale workload](../../scripts/scale/Workload/ScaleWorkload.swift)

## Estimated sync payload

On three copies per backend of the closed 10,000-group, 2 KiB seeds, an edit changed 68 KiB of final history pages for the baseline and 52 KiB for the merged model. Undo changed 60 and 52 KiB, respectively. Clean open/close changed 8 and 8 KiB. These counts measure changed 4 KiB SQLite pages after close. A provider that replaces whole history files would instead see the file-size saving. Live iCloud transfer, intermediate WAL traffic and provider chunking were outside the experiment. [Estimator](traffic.py)

## Reproduce

The measured source is at `9d0bccc` on the local `codex/storage-bakeoff` branch. From its root, on macOS with Xcode installed, use a new directory for the retained seeds.

```sh
python3 prototypes/storage-bakeoff/run.py --smoke --output /tmp/undo-six-smoke.json
python3 prototypes/storage-bakeoff/run.py --output /tmp/undo-six.json --traffic-seeds /tmp/undo-six-seeds
```

Six balanced execution orders per case used 100, 1,000 and 10,000 seed groups at both payload sizes. Each repeat added 32 edits and undid 33 groups. Five fresh processes opened independent copies of the partially undone state, checked availability, and verified subsequent Redo and Undo outside the timer. Each worker contributed 192 edit samples, 198 Undo samples and 30 verified-reopen samples per case. Timers exclude process launch and outer fixture copying. OS and filesystem caches were uncontrolled. The test machine was an arm64 Mac with 18 GiB RAM, macOS 27.2.1, Xcode 27.2 and Swift 6.4.2.

To run the new checks, export `9d0bccc` into two disposable directories. Apply `core-data-pointers.patch` and `core-data-read-ahead.patch` to both, then apply `core-data-operation.patch` and `core-data-command-first.patch`, in that order, to the merged variant. Apply `operation-checks.patch` to both and run `scripts/test-package.sh --filter StorageBakeoffOperationTests` from each source root. The save-interruption case uses the Debug build. The remaining cases run in Debug and Release. [Raw timings, sizes and diagnostics](operation-measurements.json)
