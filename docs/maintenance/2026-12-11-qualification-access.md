<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit 1.0 qualification access

[Issue #77](https://github.com/Folio-Suite/UndoKit/issues/77) · 2026-12-11 ·
[`e69715a`](https://github.com/Folio-Suite/UndoKit/commit/e69715a84b0cbedaa3dc8d736034a49d4602eb30)

**Two immediate gaps** are a signing Mac with the pinned toolchain and enough
free space for the full scale runs. Both families of 17.5 simulators are now
available. The Sonoma VM still needs a boot check. This inventory assigns the
follow-up to the maintainer (`ctwelve`) through the gates below. It grants no
waiver or candidate approval.

## Build and distribution

| Route | Evidence at inventory | Maintainer action |
| --- | --- | --- |
| Hosted builds | The [main CI run](https://github.com/Folio-Suite/UndoKit/actions/runs/48894512469) passed the [producer check](../../scripts/check-toolchain.rb) in maintenance and both package jobs on `xcode-27`. | At #87 require passing CI on the selected clean revision with Xcode 27.1 (27A9275), Apple Swift 6.4, Swift 6 mode and complete concurrency checking. |
| Local producer | `ruby scripts/check-toolchain.rb` refused Xcode 27.2 (27B52). `xcrun swift --version` reports 6.4.2. | Before #87 install and select 27.1 on the signing Mac, or approve a pin change and revalidate the producer and CI together. Recheck simulator availability under the selected Xcode. |
| Signing | `security find-identity -v -p codesigning` matched the [approved publisher and identity](../signing-identity.md). Recorded expiry is 2027-10-15 UTC. No signature was requested. | At #87 recheck validity, team and SHA-256 fingerprint, sign the XCFramework in place with the protected key, verify the secure timestamp and prove symbolication. Resolve renewal or key access before proceeding. |
| Installation | The [distribution checks](../release-qualification.md) require independent consumers. No 1.0 candidate exists yet. | At #91 install from source and the exact signed ZIP on Mac (embedded and shared) and Simulator. Check resources, reopen and staged DocC against #87's source, manifest and archive hashes. |

At #87 build macOS 14 arm64 and x86_64, iOS/iPadOS 17 device arm64 and
simulator arm64 and x86_64. Inspect platform minima, interfaces, resources and
binary/dSYM UUIDs per slice. History V2 changes Core Data queries, migration and
recovery. The risk is reading, retiring or replaying the wrong history across OS
versions. The [prepared manifest](../../UndoKit/Modules/Storage/HistoryPreparedManifest.swift)
uses fixed-width big-endian integers and unaligned loads on both architectures.
Keep [ADR 0008](../adr/0008-os-behavioral-qualification.md)'s Intel execution
waiver and exercise decoding and corruption on floor and current runtimes.
Build coverage establishes no Intel runtime result.

For #88, use copies of the four 0.2.0 histories identified by the October
qualification seal under [#76](https://github.com/Folio-Suite/UndoKit/issues/76).
Cover the development counter, checkpoints and resources separately with the
[development recipe](../history-compatibility.md) and
[migration fixtures](../../scripts/migration/README.md). Verify original hashes
after refusal and interruption, then check receipts and complete Undo/Redo
groups after migration.

## Runtime access for #89

| Target | Observed access | Maintainer action |
| --- | --- | --- |
| macOS 14 | The arm64 UTM bundle labelled Sonoma 14.6.1 has a configuration and disk. [Previous execution](https://github.com/Folio-Suite/UndoKit/issues/23) was for the beta. | Boot the VM, record guest `sw_vers` and run floor-compatible builds from the producer. If unavailable, secure another 14.x runner or Mac. |
| Current macOS | Local arm64 Mac, 27.2.1 (26B131) per `sw_vers`. | Run AppKit and SwiftUI including marked text, focus and isolated windows. |
| iOS and iPadOS 17 | `xcrun simctl list -j` shows 17.5 (21F79) for both families. [#96](https://github.com/Folio-Suite/UndoKit/pull/96) records the #75 second-window check on V2 in Debug and Release. | Repeat on the candidate, including the second window, authoritative host readback and reopen. |
| Current iOS and iPadOS | Both families have 27.2 (24B8117), the selected SDK match per `simctl runtime match list -j`. The other installed build, 24B91016s, is phone-only. | Use standard destinations and confirm both families actually ran. Exercise UIKit and SwiftUI grouping, pending/rejection, focus, scene isolation and lifecycle. |

Record actual OS builds, toolchain, configuration and candidate identity for each
run. Cover Debug and Release where applicable. 14.6.1 and 17.5 leave exact
14.0 and 17.0 unobserved. Confirm the floor selections for 1.0 or obtain the
required runtimes. The [beta substitutions](https://github.com/Folio-Suite/UndoKit/issues/27)
do not carry forward.

**Hardware questions.** Can protected files become unavailable during a pending
edit and reopen safely after unlock? Can the input method and background expiry
paths be observed on the selected runners? Start with the
[previous input and expiry procedures](../diagnostics/2026-10-18-real-native-observations.md).
For actual device lock or any unresolved physical behavior, reconnect the paired
iPhone (27.2.1, 24B156, disconnected at inventory per `devicectl`), provision
the test app and capture transitions, host receipts and reopened state. The
[handoffs](../diagnostics/2026-12-11-history-v2-icloud.md) and
[conflict readback](../diagnostics/2026-12-11-history-v2-icloud-conflict.md)
demonstrate prior phone access. They leave lock behavior open. No physical iPad
was confirmed available. If a tablet-only question survives simulation, arrange
one. Keep unresolved required behaviors open until observed or explicitly revised
by the maintainer.

## Capacity for #90

The local volume had about **12 GiB free** at inventory (`statvfs`, available
blocks). The shared Package cache alone occupied about 468 MiB (`du -sk`).
The full Mac and simulator routes both fail the host free-space requirement.
Before #90 the maintainer must provision space for evidence and caches on a
suitable volume or move to a prepared runner. Remeasure all volumes, guest
space and installed app size before running.

| [Production route](../production-scale.md) | Time and peak RSS | Owned storage and free space |
| --- | --- | --- |
| [Mac](../../scripts/check-undokit-scale.rb) | 600 s per fixture including reopens, 2 GiB combined process tree | 12 GiB evidence plus Package cache combined, 21 GiB free at fixture preflight, 20 GiB remaining |
| [Simulator full](../../scripts/check-scale-simulator.rb) | 900 s per operation, 2 GiB app | Host 12 GiB cache and evidence combined, 20 GiB free. Guest 2 GiB app and fixtures combined, 4 GiB free |
| [Physical, if needed](../../scripts/check-scale-device-evidence.rb) | 900 s per operation, 512 MiB app | 2 GiB app and fixtures combined, 4 GiB free. Recheck on the connected device |

Run one Mac scale command at a time. On physical iOS use one foreground scale
host at a time and monitor it independently from Xcode. On Mac and iOS, run
10,000 groups for each seed 11–13 with ten fresh-process reopens per seed.
Check independent expected states, ordinary heartbeat gaps
at most one second and controlled resource refusal. Retain latency, memory and
storage by environment. Simulator timings cannot establish phone performance.
Only [#92](https://github.com/Folio-Suite/UndoKit/issues/92) can authorize
publication of the exact candidate.
