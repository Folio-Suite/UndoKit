<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# When does sharing an Undo payload pay?

**Keep plain inline effects as the general baseline.** They had the fastest median edit and Undo on the large snapshot workload and need no payload table or garbage collection. Compression and sharing together earned their extra schema for repetitive, compressible histories. They reduced the closed 10,000-group file by **42.8%**, at a cost of **0.18 ms per edit** and **0.19 ms per Undo**. Compression alone was the smallest design when every text effect was unique. Encrypted effects exposed the cost of attempting compression when it saves nothing.

All four candidates retain the merged operation, Undo/Redo pointers, bounded read-ahead, and the same four durable save stages. The host uses its existing document and authoritative receipts. These are local experiments on the storage prototype branch. Adoption would need a verified upgrade from the 0.2.0 baseline. [Merged operation](operation.md) · [History compatibility](../../docs/history-compatibility.md) · [Raw measurements and qualification](payload-measurements.json)

## Speed, space, and writes

**10,000 Undo groups, 2 KiB printable fields, median per operation.** Every edit sets a new value and its inverse restores the previous one. The seed has 20,000 effect slots and 10,001 distinct logical bodies. The file-size measurement is taken after another 32 edits and 33 Undos.

| Layout | History, MiB | Edit, ms | Undo, ms | Reopen, ms | Edit / Undo WAL, KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Inline | 49.53 | 1.65 | 1.78 | 45.87 | 149 / 137 |
| Shared | 48.00 | 1.79 | 1.85 | 45.87 | 153 / 141 |
| Compressed inline | 44.00 | 1.73 | 1.88 | 48.17 | 133 / 133 |
| Compressed shared | 28.35 | 1.83 | 1.97 | 43.73 | 153 / 153 |

The seed contained **41.31 MiB** of encoded effects inline. Sharing reduced the bytes physically stored for effects to **20.66 MiB**. Compression alone stored **27.31 MiB** and compressing the shared bodies stored **13.66 MiB**. The whole file also contains Actions, receipts, indexes, and SQLite page slack.

Closed history in MiB across all six snapshot cases follows. The 64-byte fields show how little space payload changes buy when other records dominate the file.

| Groups / field | Inline | Shared | Compressed inline | Compressed shared |
| --- | ---: | ---: | ---: | ---: |
| 100 / 64 B | 0.35 | 0.36 | 0.35 | 0.36 |
| 100 / 2 KiB | 0.98 | 0.84 | 0.88 | 0.59 |
| 1,000 / 64 B | 1.33 | 1.32 | 1.32 | 1.31 |
| 1,000 / 2 KiB | 5.39 | 5.12 | 4.80 | 3.09 |
| 10,000 / 64 B | 11.11 | 10.98 | 11.13 | 10.99 |
| 10,000 / 2 KiB | 49.53 | 48.00 | 44.00 | 28.35 |

The write-ahead log (WAL) measurement counts journal frames while a reader holds a snapshot across open, one operation and close. A separate experiment compared pages from independently closed copies before and after the same operation. Opening and closing by itself wrote two journal frames in every layout. Marginal edit and Undo costs include the normal save boundaries.

| Layout | Edit p95, ms | Undo p95, ms | Reopen p95, ms | Changed file pages, edit / Undo, KiB |
| --- | ---: | ---: | ---: | ---: |
| Inline | 4.09 | 2.66 | 70.03 | 64 / 52 |
| Shared | 4.68 | 3.27 | 57.08 | 64 / 56 |
| Compressed inline | 2.35 | 3.00 | 106.03 | 48 / 60 |
| Compressed shared | 4.65 | 2.92 | 60.50 | 64 / 56 |

These page counts give two bounded sync estimates. A provider uploading entire closed files could benefit from the full size reduction. A provider transferring changed pages might see **64 KiB** per edit for either plain inline or compressed shared on this case. WAL traffic and closed-page differences are measured locally. Live iCloud transfers, physical flash writes and battery use were outside the experiment. The reopen p95 ranges from 57 to 106 ms on this shared Mac. Small changes in median reopen deserve less weight than the measured file sizes.

## Reuse and compressibility are independent

Each row reports the closed file size in MiB for 1,000 groups with 2 KiB fields. The unique fixture includes sequence and direction in the encoded effect. The cycling fixture uses eight recurring values plus the initial empty value. The host applies the same sequence for each of the four layouts within each row. In both controls the audit reconstructed all original effects, comparing the ordered logical bytes across layouts before and after the timed work.

| Distinct bodies in 2,000 seed slots | Inline | Shared | Compressed inline | Compressed shared |
| --- | ---: | ---: | ---: | ---: |
| 2,000 · every effect unique | 5.39 | 9.47 | 4.81 | 5.31 |
| 1,001 · adjacent snapshots | 5.39 | 5.12 | 4.80 | 3.09 |
| 9 · eight recurring values plus the initial value | 5.39 | 1.07 | 4.80 | 1.05 |

With zero reuse, compressed inline wrote 29 journal frames on edit, against 33 for plain inline and 41 for compressed shared. With eight recurring values, digest sharing alone saved 80% of the history, and compressing its nine distinct bodies saved another 14 KiB. In that case edit WAL was 30 frames inline, 37 shared, 29 compressed inline, and 34 compressed shared. High reuse can buy a much smaller backup while still increasing incremental writes.

**Incompressible control.** A deterministic benchmark-only host codec supplies AES-GCM ciphertext for the same 1,000 edits and 2 KiB fields. Ciphertext and authentication tags accounted for 95.1% of the encoded bytes, with 7.9999 observed bits per byte. All 2,130 effects after the timed workload took the raw fallback and the two layouts reproduced identical logical bytes. Both closed files occupied 5.39 MiB. Plain → compressed inline medians were **1.589 → 1.764 ms edit**, **1.710 → 1.892 ms Undo**, and **16.604 → 16.138 ms reopen**. Across six paired repeats the median overhead was 10.4% on edit and 7.8% on Undo. The codec itself ran in both workers. [Ciphertext workload](ciphertext-effects.patch) · [Distinct effects](distinct-effects.patch) · [Recurring values](hot-effects.patch)

## What made pruning safe

The inline models have 11 entities with 107 attributes. Sharing brings that to 12 entities with 105 attributes. It replaces six Action attributes with four on the shared body and adds two explicit lookup indexes. Both designs have four relationships, and compression adds no entities, attributes or indexes.

Sharing uses a single body table per history file with a unique SHA-256 digest. Each Action has two indexed digest fields. The digest covers a length-delimited UTF-8 family, version, and the original encoded payload. A candidate match must also pass an exact comparison of those fields. Pruning counts both roles across every scope and deletes the final owner's body in the same save as the Actions and retired receipts. There is no persistent reference count. A pending host acceptance keeps its own recovery data. Its command can be finalized after another scope prunes the last accepted copy. [Sharing](core-data-shared-payload.patch) · [Digest references](core-data-payload-digests.patch) · [Pruning and recovery tests](payload-checks.patch)

Compression adds a one-byte raw marker or a DEFLATE marker and four-byte original length. The writer tries compression on encoded bodies of at least 256 bytes and only keeps a compressed frame that fits in the original byte count. Compressed sharing packs a new body once. Reads check the declared length, end of stream, absence of trailing bytes, the 64 MiB output limit and the original digest before host delivery. A model version marker distinguishes the two byte formats. Two-way opening checks for the inline variants refused the other model and preserved the source. [Effect framing](core-data-effect-frame.patch) · [Inline compression](core-data-inline-packed.patch) · [Compressed shared bodies](core-data-pooled-packed.patch)

Restart testing found a separate defect. A legal family whose UTF-8 contains a NUL was truncated in a Core Data text field. All four variants store exact UTF-8 bytes in the existing family fields for pending commands, effects, checkpoints and presentation. Tests reopened those fields and recovered an interrupted host acceptance. They covered a leading byte-order mark and malformed encodings. [Inline fix](core-data-inline-family.patch) · [Shared fix](core-data-payload-family.patch) · [Regression tests](payload-family-checks.patch)

For each layout, four differently seeded runs each submitted 1,000 commands including 100 two-member groups, reconstructed retained states, pruned 999 groups, and reopened in a fresh process. Every run verified **999 retired receipts, 115 surviving Actions, 1,102 deliveries, and 1,212 applied members**. Both shared variants retained exactly **137 reachable bodies** with zero dangling references or orphans. File sizes after pruning include free pages available for reuse.

| Layout | Prune 999 groups, seconds | Closed file after prune, MiB | Release tests passed | Debug tests passed |
| --- | ---: | ---: | ---: | ---: |
| Inline | 0.294 | 2.93 | 162 | 176 (full) |
| Shared | 0.389 | 2.80 | 166 | 12 (focused) |
| Compressed inline | 0.294 | 1.89 | 166 | 11 (focused) |
| Compressed shared | 0.389 | 2.03 | 170 | 16 (focused) |

Each Release run included the scale smoke test. Debug controls covered interrupted acceptance and recovery, corruption, atomic multi-member Undo, branches, and exact receipts after pruning. All four benchmark workers independently passed seven checks, including refusing a matching tip with an altered interior receipt. The compressed shared framework also built for arm64 iOS with the iOS 27.2 SDK and iOS 17.0 deployment target. All runtime results above are from macOS.

## Why these four layouts

The first pool used Core Data relationships. At the default 4 KiB page size, 10,001 shared 2 KiB bodies took 10,000 leaf pages, leaving 17.74 MiB unused on those leaves. Rebuilding a smaller, 1,000-group snapshot history at 4, 8, and 16 KiB pages lowered the linked file from 4.99 to 3.75 to 3.59 MiB. Median edit WAL climbed from 153 to 225 to 433 KiB. We kept 4 KiB for the final comparison. [Page-size experiment](page_sizes.py)

SQL traces showed that using Core Data relationships touched existing body rows on Undo, even with inverse relationships removed. Indexed scalar digest references avoided those writes. A separate comparison traced most of the early pruning improvement to fetching a batch of Actions in one query. With that change in both stores, pruning 999 groups took 0.318 seconds inline and 0.389 seconds with the first linked pool. Every finalist uses the same batch fetch.

The older single-scope, single-member Git-inspired prototype clocked **0.37 ms edit**, **0.37 ms Undo**, **18.95 ms reopen** and **48.02 MiB** in the earlier 10,000-group, 2 KiB run. Extending that store to the same grouped Undo, pruning, and exact recovery tests would allow a fair engine comparison. [Object store](Sources/Bakeoff/ObjectHistory.swift) · [Earlier comparison](README.md)

## What carries over to a recipe graph

In KitchenKit’s Tomato Soup fixture, the second revision adds author attribution and reuses both the ingredient section (“4 tomatoes”) and instruction section (“Simmer”). Four references could point to two immutable section values while both revision identities stay distinct. The transferable idea is content identity over a canonical encoding and reclamation when the last owning reference disappears. KitchenKit owns revision order, pins, and the sharing boundary. Measuring reuse and encoded sizes in real recipe revisions would tell us whether a common store pays for its schema. [KitchenKit revision fixture](https://github.com/ctwelve/KitchenKit/blob/a7e84f43931236f7d51f5b6cf507f2c5db4cd779/Tests/Persistence/CoreDataRecipeRepositoryTests.swift#L141-L182)

## Reproduce

Run from the repository root on a Mac with Xcode. The primary comparison used revision `97549df`, Release Swift 6.4.2 on macOS 27.2.1, default 4 KiB SQLite pages and eight balanced orders per case. Each layout contributed 256 edits, 264 Undos, and 40 fresh-process reopens per case. Timers exclude process startup, copying and post-operation checks. After each edit and Undo the worker checks the host value and receipt count. Reopen verifies the accepted identities and exercises both remaining traversal directions. Filesystem caches were uncontrolled. Reported sizes exclude the host document.

```sh
python3 prototypes/storage-bakeoff/run.py --compact-payloads --output /tmp/payloads.json --traffic-seeds /tmp/payload-seeds
python3 prototypes/storage-bakeoff/run.py --compact-payloads --build-only > /tmp/payload-workers.json
python3 prototypes/storage-bakeoff/payload_io.py --worker-paths /tmp/payload-workers.json --seeds /tmp/payload-seeds --output /tmp/payload-io.json
python3 prototypes/storage-bakeoff/traffic.py --worker-paths /tmp/payload-workers.json --seeds /tmp/payload-seeds --output /tmp/payload-pages.json
```

For a sensitivity run, apply just one fixture patch to the benchmark worker in a disposable checkout and use `--compact-payloads --depths 1000 --payload-bytes 2048`. The recorded ciphertext control paired only the inline workers and used six repeats. The evidence includes the exact additional drivers, patches, per-run samples, hashes of compiled libraries and models, SQL audits, and test outcomes. Earlier relationship runs used `f9914cb`, and the comparison of reference types used `d34b903`. [Measurement record](payload-measurements.json)

To qualify the compressed shared variant, apply the production overlays in the order in `build_executables` for `packedDigests` to a disposable checkout, including the leading pointer overlay. Then apply `operation-checks`, `payload-checks`, `payload-family-checks`, `payload-digest-checks`, `inline-packed-checks`, and `pooled-packed-checks` in that order. Run `scripts/test-package.sh --filter StorageBakeoff` in Debug and `UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh -c release`. The mixed pruning driver uses the existing Release product’s `ScaleProbe create STORE CREATE_REPORT 1000 SEED` followed by `ScaleProbe reopen STORE REOPEN_REPORT`. [Build and measurement runner](run.py)
