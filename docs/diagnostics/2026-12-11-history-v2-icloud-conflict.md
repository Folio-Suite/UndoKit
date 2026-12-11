<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Divergent edits to one document on iCloud Drive

On December 11, 2026, iCloud Drive produced genuine conflict versions for both the Durable Notes document and its UndoKit V2 history. Both a Mac and a physical iPhone reported them through `NSFileVersion`. Both original author branches were recovered from the provider’s files. The Mac also received an intermediate combination of files from different authors. UndoKit suspended that combination before delivering an operation to the host.

## The two saves

Both endpoints verified the SHA-256 digests of the same closed note and SQLite database with two host receipts. Each independently changed the title and body in one ordinary UndoKit edit on a private copy, closed its writer, and preserved its three-receipt branch. Each then asked `NSFileCoordinator` for write access to both original iCloud paths, checked that its local provider still showed the original two files, and atomically replaced each file with the corresponding closed branch bytes. Both guards passed. This exercised a host publishing independent closed edits. No device network or account settings were changed.

The iPhone began its coordinated save at 15:58:56.797 Central and the Mac at 15:58:56.968, about 171 ms apart by their own clocks. In the following 90 seconds the Mac sampled 84 times and the iPhone sampled 82 times. The iPhone’s pair became current on both. The Mac first saw the iPhone’s note beside the Mac’s history 7.7 seconds after its save and still saw that mix at 8.8 seconds. By 12 seconds both endpoints reported a conflict version for each file, with `isConflict == true`. Each version’s bytes matched the corresponding Mac original on both devices.

| Provider-supplied branch | Note.json SHA-256 | History.sqlite SHA-256 |
| --- | --- | --- |
| Mac, conflict versions | `fe686ec0d813d7f0da83420e8ccbaaf01e1cb43d96d2edb08893862dd5fb3bc7` | `15b949e8d0926a7bba3bb860c5dde2da3180d164163bf88b91e04b4b790b7eea` |
| iPhone, current versions | `f79603ea36f5fdfda956be997629c7a14449242961680dfb0f52d3d357fb07b4` | `4eab4b0798fb3b7c3d7dc655129bb6cfb9e88f2ef178ae27b2cf64a91f2fd72d` |

## Receipt and document checks

The Mac reopened private copies assembled from the actual provider files. The Durable Notes host counted calls to its delivery and outcome-lookup methods. After a successful open, the verifier undid both fields to their original values, redid both fields to their author's values, closed, and reopened.

| Note author | History author | Opening result | Verification |
| --- | --- | --- | --- |
| Mac | Mac | Ready | Receipts 3 → 4 → 5 → 5, zero fresh deliveries |
| iPhone | iPhone | Ready | Receipts 3 → 4 → 5 → 5, zero fresh deliveries |
| Mac | iPhone | Suspended, `identityConflict` | Zero deliveries or outcome lookups, source hashes unchanged |
| iPhone | Mac | Suspended, `identityConflict` | Zero deliveries or outcome lookups, source hashes unchanged |

The naturally mixed snapshot the Mac captured during transfer independently produced the same refusal as the last row. It contained the actual bytes observed together before resolution.

## Whole-branch resolution

After preserving both branches and verifying all four combinations, the test host explicitly chose the complete Mac branch. It checked that the current pair and both unresolved versions still matched the capture, wrote both files together under coordination, and marked both Apple conflict versions resolved. At 16:03:06 Central a fresh Mac process saw the chosen bytes while the provider still reported two unresolved versions. At 16:03:08 it reported zero. By 16:03:12 it also reported both files uploaded. A subsequent read confirmed the same hashes, zero versions and both conflict flags cleared.

A fresh read-only iPhone app opened the same folder through Files. At 16:10:31 Central, it read the previous iPhone pair. At 16:10:32, it read the chosen Mac note alongside the old iPhone history, the other crossed combination from the table. No unresolved versions were reported on any of its four reads. At 16:10:33 and again at 16:10:34 it read both chosen Mac hashes. A private copy reopened with zero deliveries and verified receipt counts 3 → 4 → 5 → 5 across Undo, Redo and fresh reopen. The iPhone read each file under coordination and attempted the host reopen once both hashes matched. The zero-delivery refusal for its intermediate combination was measured separately on the Mac.

The two directions illustrate why the host’s receipt check must remain active even after the provider reports a resolved conflict. File-level resolution and the arrival of a coherent note/history pair occurred at different times.

The framework and sample came from commit `1ba069766c7245e0a83c5edc79558735207cfba8`. Both Release binaries used Xcode 27.2 (27B52) and identical tracked framework inputs, SHA-256 `78074457507d2faea837546b91ab77c05353e0f19d12c0856680c9c2e5d2df84` over the sorted-key JSON map of 98 relative filenames to SHA-256 digests. The Mac ran macOS 27.2.1 and the iPhone 16 Pro Max ran iOS 27.2.1. The development connection carried the start time, app and diagnostic copies. The contested files and peer markers traveled through same-account iCloud Drive. The result covers one conflict and this host’s explicit resolution policy. See the [closed-writer round trips](2026-12-11-history-v2-icloud.md) for fresh and migrated stores.

The private evidence archive retains both author branches, both endpoints’ provider conflict files, the measurements and the harness. Its SHA-256 is `b3c5d270501e1deeeb67955fe16ce24718dcf2145828fa38a8dc15e8ef246d02`. The synthetic iCloud folder and the temporary iPhone apps and test runner were removed after verification.
