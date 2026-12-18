<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Qualify an exact release candidate

Use the coordinator from reviewed `main` with the clean candidate checkout
and the original [preparation result](candidate-preparation.md). Use the
manifest SHA-256 returned by preparation. Refresh the protected branch refs,
release inventory and independently verified tags as described in the
[forward-port audit procedure](forward-port-audit.md). Choose the current OS
versions for this release review. Record actual runtime builds alongside the
required macOS 14, iOS 17 and iPadOS 17 floor observations.

```sh
ruby scripts/release/qualify.rb \
  --source "$SOURCE" --branch "$BRANCH" \
  --candidate "$CANDIDATE" --manifest-sha256 "$MANIFEST_SHA256" \
  --releases "$RELEASE_INVENTORY" --reviews "$FORWARD_PORT_REVIEWS" \
  --current-macos "$MACOS_VERSION" --current-ios "$IOS_VERSION" \
  --current-ipados "$IPADOS_VERSION" \
  --run all --evidence "$MANUAL_PACKET" --output "$NEW_OUTPUT"
```

Use a fresh output directory outside the source and candidate. Include
`--profile recovery-patch` for a patch changing History recovery, refusal
or reopen. The audit also selects this profile if it discovers the
unpublished #127 fix on the candidate's maintenance branch. Use the
recovery-patch gates to exercise refusal after both Discard and reconciliation
of an unsupported Draft Journal. Verify preserved History, host state and
receipts after each attempt. Reopen in a fresh process and verify eligibility
and the authoritative receipt outcome again.

Omit `--evidence` to list open manual checks. Use repeated `--run CHECK`
arguments to select repeatable checks or omit `--run` to assess the manual
packet and audit alone. The repeatable checks verify candidate integrity, run
the Debug and Release package suites, exercise the macOS process interruption
case and compile the DocC examples in both configurations. With `--run all`,
`native-mac-debug` and `native-ios-debug` also run both native test bundles
on the Mac and the current iOS simulator. These Debug results leave the
Release floor and current runtime checks open. Use the candidate’s recorded toolchain. The candidate verifier reads the retained signed
artifact and uses temporary storage to inspect it. The coordinator does
not sign or publish. SwiftPM and Xcode may fetch dependencies.

## Retain manual evidence

Keep an owner-only JSON packet with `schemaVersion` 1, an exact `candidate`
object and a `checks` array. Copy `branch`, `sourceCommit`, `candidateID`,
`manifestSHA256` and `archiveSHA256` from the qualification report into
`candidate`. Each manual check supplies one receipt. For example, a floor
runtime receipt can have the following shape.

```json
{
  "check": "macos-floor",
  "status": "passed",
  "kind": "runtime",
  "route": "native-project",
  "configuration": "Release",
  "toolchain": {"xcodeVersion": "27.2", "xcodeBuild": "27B52", "swiftVersion": "6.4.2"},
  "environment": {
    "platform": "macOS",
    "osVersion": "14.7",
    "osBuild": "23H124",
    "execution": "vm",
    "architecture": "arm64"
  },
  "observation": "Native Undo after marked text and focus change preserved the expected receipts and window isolation.",
  "artifact": {
    "path": "retained/macos-floor.json",
    "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }
}
```

Copy the check's method, route and configuration from `qualification.json`.
Record the actual installed route, toolchain and runtime. The recorded
execution can be `host`, `hardware`, `vm` or `simulator` where applicable.
An iPhone report requires `iOS` and an iPad report requires `iPadOS`.
Compile with the candidate’s recorded toolchain and document how the build was installed
when an older OS runs the test. A build receipt cannot satisfy runtime gates.
Retain the commands, case mapping and observations in a file relative to
the packet and hash its unchanged bytes. The reviewer opens the retained
evidence and verifies each claimed observation. Use `failed` or `missing`
with the available private details for failed, skipped or unavailable work.

Use the [qualification policy](../release-qualification.md) for the native
behavior matrix, supported [History upgrades](../history-compatibility.md)
and candidate distribution checks. For `history-upgrade`, exercise the exact
candidate on copies of the four [installed histories](../../scripts/migration/README.md)
and other supported baselines. Check authoritative receipts and grouped
Undo/Redo after reopening. Verify the originals after successful and refused
attempts. Summarize the behavior and any new fixture coverage under the
[installed-history policy](../release-qualification.md#installed-history-compatibility-evidence).
The Swift regression suite and historical reader check alone cannot qualify
the candidate binary.

For `physical-behavior`, record the specific question and why the available
simulator, VM or runner cannot answer it. A passing observation requires
hardware. A waiver requires a retained maintainer decision for the exact
candidate. Use `status` `waived`, a GitHub issue or issue-comment URL in
`authority`, the retained `artifact` and `observation`, and the accepted
`limitation`. Use `file-protection`, `input-interaction`, `interruption` or
`no-unresolved-physical-question` as applicable.
The retained decision JSON contains exactly `schemaVersion` 1,
the same five-field `candidate` as the packet, the matching `authority` and
`limitation`, a named `maintainer`, private `rationale` and `decision` set to
`accepted`. Independently verify the decision maker’s authority and the
scope at the linked issue, then pass the reviewed file’s SHA-256 as
`--reviewed-waiver "$DIGEST"`. A file hash alone cannot authenticate its author.
Dedicated Intel execution is already waived by [ADR 0008](../adr/0008-os-behavioral-qualification.md).

## Use the existing production runners

Run these from the candidate checkout and retain the original reports.

| Check | Procedure |
| --- | --- |
| `scale-mac` | Run `ruby scripts/check-undokit-scale.rb --output "$MAC_SCALE"`. Reference the resulting `report.json` as the artifact. |
| `scale-ios` | Follow [production scale](../production-scale.md) for the full simulator or physical procedure. Reference the JSON from `scripts/check-scale-device-evidence.rb` as the artifact. Supply `buildManifest` in the same format as `artifact`, pointing to the exact external build manifest used for the check. |
| `scale-performance` | Use `status` `advisory`, record the observed environment and include applicable numeric `measurements` fields `groups`, `submissionP95Seconds`, `reopenP95Seconds`, `peakResidentBytes` or `peakOwnedAllocatedBytes`. |
| `installed-package` and `installed-native` | Run `scripts/check-consumer.sh --route both --platform both --configuration Release --installation both --keep`, repeat with `--configuration Debug` for integration changes and retain the separate route results. |
| `installed-binary` | Run `scripts/check-binary-consumer.rb --xcframework "$CANDIDATE/UndoKit.xcframework" --platform both --installation both` with the signed candidate. Retain the installed consumer's result and runtime/resource identity. |
| `distribution-archive` and `symbolication` | Retain archive, export and launch observations and verify the candidate dSYM resolves a useful frame. Match source, binary and dSYM UUIDs. |
| `architecture-builds` | Review the exact candidate and producer provenance for all declared variants, compiler settings, interfaces, resources, deployment floors and binary/dSYM UUIDs. |
| `docc-links-license` and `hosted-documentation` | Follow [DocC staging and hosting](../documentation-site.md#stage-a-release). Retain the link, license, provenance and staged preview results. |

Before approval, serve an unchanged copy of the candidate’s staged `site/`
at `/UndoKit/versions/<version>/` on a private preview host. Verify the
`siteTreeSHA256` from the manifest, direct navigation and refresh at
`documentation/undokit/`, asset loading and search. Retain the observed
preview routes and hash. Check the public numbered and Latest routes after
[website publication](../release-preparation.md#publish-the-approved-candidate).

Keep seeds 11–13, 10,000 groups per fixture and ten distinct fresh-process
reopens per seed. Review declared resource guards, preserved state, controlled
refusal and responsiveness. Simulator smoke leaves the full scale gate open.
A full simulator run covers the portable workload in that environment.
Use physical runs for physical observations and measurements.

## Review the result

Exit 0 means every required check and the exact-candidate forward-port audit
are ready for maintainer review. Exit 1 identifies unresolved checks in the
reports. Exit 2 identifies an invalid input or candidate that cannot be assessed.
Use a fresh output directory when repeating qualification, preserving the earlier
reports and original retained inputs.

`qualification.json` and `review-summary.md` record the candidate and
staged documentation identities, methods, results, environment metadata,
accepted limitations and authority. The summary includes the sanitized JSON's
SHA-256. The output's `private` directory contains raw runner evidence, manual
packet details and the full audit. Share the two sanitized files and retain
the private directory and referenced original artifacts for review under
restricted access. Keep credentials out of evidence files.

An audit of a maintenance patch can list pending destinations on newer lines.
Any missing or failed mandatory evidence for this candidate blocks readiness.
The [release procedure](../release-preparation.md#qualify-and-obtain-approval)
requires separate exact-candidate approval and a refreshed forward-port audit
before publication.
