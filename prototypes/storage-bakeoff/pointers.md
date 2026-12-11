<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# How much does a durable Undo/Redo pointer buy Core Data?

**The pointer variant removed 14.11 ms of the 15.70 ms Undo latency gap, or 89.8%.** In the same 10,000-group, 2 KiB case that previously showed a 42× difference, this run measured median Undo at 16.07 ms for stock Core Data, 1.96 ms for Core Data with pointers, and 0.36 ms for the object store. The stock-to-object ratio was 44.1× this time. The pointer change delivered an 8.2× speedup inside Core Data. The object store kept a 5.4× advantage over the pointer variant.

With pointers, the object store’s remaining median advantage on Undo is 1.59 ms. Its advantage on reopen is still 89.82 ms. Both validate the complete set of accepted receipts. The results favor persisting the editing position and examining reopen separately before committing to a replacement store.

## Three-way Release measurements

The order in every cell is **stock Core Data / Core Data with pointers / Git-inspired object store**. The Core Data variants use the same session, host, receipt validation, and submission API. Each completed edit or inverse passes through the same four history save stages and one independent host commit. The object store uses direct SQLite and matches those stages for the supported workload.

| Seed groups | Field | Edit (ms) | Undo (ms) | Reopen (ms) |
|---:|---:|---:|---:|---:|
| 100 | 64 B | 2.13 / 1.63 / 0.31 | 2.69 / 1.84 / 0.31 | 14.47 / 13.74 / 1.67 |
| 100 | 2 KiB | 2.13 / 1.64 / 0.34 | 2.61 / 1.86 / 0.35 | 14.39 / 13.59 / 1.56 |
| 1,000 | 64 B | 4.19 / 1.68 / 0.30 | 6.19 / 1.90 / 0.30 | 22.53 / 19.57 / 3.03 |
| 1,000 | 2 KiB | 4.20 / 1.70 / 0.35 | 6.18 / 1.93 / 0.36 | 28.63 / 23.67 / 3.16 |
| 10,000 | 64 B | 10.83 / 1.63 / 0.33 | 14.96 / 1.87 / 0.32 | 79.00 / 65.64 / 15.89 |
| 10,000 | 2 KiB | 11.69 / 1.73 / 0.36 | 16.07 / 1.96 / 0.36 | 118.38 / 107.28 / 17.47 |

### p95 latency

The 10,000-group, 2 KiB reopen had a wide tail. The p95s below are the 29th of 30 fresh-process observations per backend. All six paired repeats favored pointers for median Undo in that case. Two of the six had a slower median reopen with pointers than with stock Core Data.

| Seed groups | Field | Edit (ms) | Undo (ms) | Reopen (ms) |
|---:|---:|---:|---:|---:|
| 100 | 64 B | 4.69 / 2.24 / 0.49 | 4.25 / 2.51 / 0.54 | 17.95 / 17.98 / 2.03 |
| 100 | 2 KiB | 2.59 / 2.40 / 0.54 | 4.36 / 3.71 / 0.52 | 16.97 / 15.97 / 1.81 |
| 1,000 | 64 B | 5.40 / 4.13 / 0.44 | 7.39 / 2.95 / 0.39 | 30.02 / 23.71 / 3.24 |
| 1,000 | 2 KiB | 7.08 / 4.32 / 0.47 | 7.24 / 2.29 / 0.45 | 107.77 / 96.53 / 3.39 |
| 10,000 | 64 B | 13.42 / 1.99 / 0.59 | 17.84 / 2.31 / 0.39 | 85.45 / 69.65 / 16.45 |
| 10,000 | 2 KiB | 15.10 / 5.09 / 0.83 | 21.44 / 3.22 / 0.54 | 396.37 / 218.64 / 19.99 |

## Where the time went

We divided the time saved by the pointer variant by the time saved by the object store, using contemporaneous, unrounded medians. For the 10,000-group, 2 KiB case, the shares of the absolute latency gap were 87.9% for edit, 89.8% for Undo, and 11.0% for reopen. Across the six individual repeats, Undo’s share ranged from 88.4% to 90.3%. The smaller 100-group, 2 KiB case saved 0.74 ms per Undo. The 10,000-group case saved 14.11 ms.

A separate trace of the large fixture explains the result. Stock Core Data fetched the 1,000-group position window twice during Undo, once to choose a target and again to publish availability. With pointers, both broad fetches disappeared. SQLite’s query plan used the existing unique index on scope and group key to resolve the target. The remaining queries still loaded the target for history finalization and handled transaction and member bookkeeping. Core Data SELECT counts fell from 28 to 24 on Undo and from 22 to 18 on edit. Both Core Data variants issued six SQL transaction pairs for the traced operation and the same number of row inserts, updates and deletes. The largest observed change was the number of rows read.

The prototype adds two group keys, a Redo depth and a tracking flag to each scope. Each original Undo Group can link to its previous Undo group and its next Redo group. Finalization moves the heads atomically with the accepted history entry. The common availability check reads the scope heads, and delivery resolves its target by the existing scoped key. A new edit can also skip searching for a displaced Redo branch when the Redo head is empty. A real branch still marks displaced groups. The reported gain for Undo therefore includes both the narrower target/availability reads and the cost of persisting the pointers.

The depth counter enforces the ordinary Undo window. Recording-mode changes, inverse rejection, pruning, and a narrower window that puts the current position out of range use the original traversal. This is a new-store prototype. Its altered Core Data model still needs a versioned migration and compatibility testing for 0.2.0 stores. [Core Data patch](core-data-pointers.patch)

## What might travel over sync?

We took copies of the closed 10,000-group, 2 KiB seeds and performed one operation per copy. The table reports medians from three independent copies per backend per operation. Undo here is the first Undo at the tip of the seed. The host is the same independent SQLite document used for timings. A host app's document format determines its own contribution.

**Changed durable-page payload.** The observed databases use 4 KiB pages. Core Data’s heads and neighbor keys ride on scope and group rows already written during finalization. A large reduction in local reads can therefore accompany a small increase in changed bytes.

| Single operation | Stock Core Data | Core Data + pointers | Object store | Host, separately |
|---|---:|---:|---:|---:|
| Edit | 52 KiB | 56 KiB | 28 KiB | 16 KiB |
| Undo | 52 KiB | 60 KiB | 28 KiB | 16 KiB |
| Open and close | 8 KiB | 8 KiB | 0 KiB | 0 KiB |

The pointer variant changed one extra history page on edit and two on Undo. Including the separate host, the Undo page scenario totals **68 KiB stock, 76 KiB with pointers, and 44 KiB with objects**. The object store’s edit had wider variation. The three history observations were 28, 28 and 64 KiB. These measurements are specific to this file layout and workload.

If the provider replaces each changed file wholesale after a single edit or Undo, the corresponding history payloads are **51.82, 52.25 and 47.64 MiB**, plus 43.97 MiB for the changed host file in all three cases. That puts the stock and pointer variants at 95.80 and 96.22 MiB total. A clean open/close also changed two history pages on both Core Data variants while leaving the host untouched. A byte comparison located the Core Data changes on the SQLite header page and the page containing the scope record. Two header counters advanced and Core Data incremented the scope row’s version (`Z_OPT`). Three byte positions changed in total. The object store’s clean open/close changed zero durable bytes in these observations.

The page scenario counts changed or newly added SQLite pages at matching offsets in the final files. The whole-file scenario counts the entire final contents of every changed durable file. Empty WALs, shared-memory files, and owner locks are tracked separately. The estimator rejects a nonempty WAL or rollback journal. A file provider could batch, compress, or re-chunk changes, and intermediate WAL traffic can differ from a pair of closed snapshots. These are payload scenarios for coherent snapshots. Live iCloud transfer volumes and conflict resolution remain unmeasured. The object store also packages its immutable objects inside one SQLite file.

## Method and checks

On an arm64 Mac with 18 GiB RAM, macOS 27.2.1, Xcode 27.2 and Swift 6.4.2, all three stores ran the same seeded 64-byte and 2 KiB field replacements at 100, 1,000, and 10,000 groups. Every repeat used copies of closed seeds, applied 32 edits, then undid 33 groups. Five fresh processes reopened independent copies of that partially undone state and verified the next Redo and Undo. Reopen timing includes opening the independent host and history, validating all accepted receipt identities, and reading availability. The follow-up semantic checks are outside the timer. Process launch and fixture copying are excluded. Filesystem caches and other system activity were uncontrolled.

Each case used all six backend orders, yielding 192 edit, 198 Undo, and 30 reopen observations per backend. Medians pool samples by case. The p95 uses nearest rank. The two compiled Core Data models and libraries have distinct hashes. Both were built from the same production source tree, with the experimental patch applied only to the pointer build.

All three workers recovered the edit once after an abrupt process exit following host commit, refused mismatched forks carrying identical text, and preserved the correct Undo/Redo branch after editing behind the tip and reopening. The pointer model also passed all 157 existing Release tests, including the opt-in scale/reopen test run separately. The timing workload uses one member per group. Live iCloud transport and power loss were outside this run.

## Reproduce

The experimental source is at `ec158d1` on the local `codex/storage-bakeoff` branch. From the repository root, choose a new directory for the retained seeds.

```sh
python3 prototypes/storage-bakeoff/run.py --output /tmp/three-stores.json --traffic-seeds /tmp/undokit-traffic-seeds
python3 prototypes/storage-bakeoff/run.py --build-only > /tmp/undokit-workers.json
```

Extract the two worker paths and run the traffic probe.

```sh
stock_worker=$(plutil -extract core raw -o - /tmp/undokit-workers.json)
pointer_worker=$(plutil -extract pointers raw -o - /tmp/undokit-workers.json)
python3 prototypes/storage-bakeoff/traffic.py --stock-bin "$stock_worker" --pointer-bin "$pointer_worker" \
    --seeds /tmp/undokit-traffic-seeds --output /tmp/undokit-traffic.json
```

To repeat the SQL diagnostic, use a fresh copy of the appropriate retained seed and its corresponding executable.

```sh
"$worker" core trace "$seed_copy" 10000 32 2048 -com.apple.CoreData.SQLDebug 1
```

The evidence includes every timing, run order, file size, binary and model hash, changed-page observation, and the SQL summary. [Three-store measurements](three-store-measurements.json) · [Earlier two-store report](README.md)
