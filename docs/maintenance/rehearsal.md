<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# First patch rehearsal and readiness

This is the December 13, 2026 report for [M17](https://github.com/Folio-Suite/UndoKit/issues/154)
and [M18](https://github.com/Folio-Suite/UndoKit/issues/155). The scope is release
engineering. The maintainer still decides the fixes, release date and exact
candidate. The exercise grants no permission to fix, sign, tag or ship 1.0.1.

## Inputs and isolation

The reviewed starting points were `main` at
`a2af67e992808a7344a7ebc7c0f79af054264475` and `maintenance/1.0` at
`eaadae348a5fff7cf28da5880842be1adae60cdc`. The integrated tooling revision
was `7a8cea4fd539bebe96cd9afb69e46dad528d5c91`. Use the PR record for any
subsequent review fixes and verification of the final revision.

The [publication test](../../scripts/release/publish_test.rb) built a synthetic
1.0.1 while 1.1.0 qualified and 1.2.0 was in development. A fictional recovery
case based on [#127](https://github.com/Folio-Suite/UndoKit/issues/127) asks
whether an unsupported Draft Journal still blocks edits after discard or
reconciliation, with unchanged host state and receipts. Numbers 130 and 131
inside the fixture are local placeholders. The regression observations and
runtime outcomes are simulated. No report or user History was imported.

The fixture uses a temporary Git repository, disposable SSH key, simulated
Apple signing tools, a file-only Git transport and a local GitHub replacement.
It cannot send a release, a decision or a tag to GitHub. The website fixtures
read local files. No rehearsal version was published, no website was changed
and no real approval was recorded.

Only the disposable test copy of the qualification policy accepts reports
marked `simulated`. The live freeze, verification and public installation
commands reject those reports even when the digests match.

## Repeat the exercise

Use a Mac with the [pinned tools](../../CONTRIBUTING.md#build-and-validation).
Choose a new private directory for each attempt. Keep the rehearsal assets
out of production release storage.

```sh
set -e
umask 077
work=$(mktemp -d)
for suite in maintenance/ci-workflow maintenance/ci-gate maintenance/forward-ports \
  release/forward-port-audit release/preflight release/prepare release/qualification \
  release/assets release/approval release/public-install release/website-handoff repository/settings
do
  ruby "scripts/${suite}_test.rb"
done
ruby scripts/test-native-consumer.rb
UNDOKIT_REHEARSAL_OUTPUT="$work/downloads" ruby scripts/release/publish_test.rb
REHEARSAL_RECORD="$work/downloads/rehearsal.json"
shasum -a 256 "$REHEARSAL_RECORD"
```

Use the record only after the complete suite succeeds. The export refuses
an existing destination and retains the five exact simulated downloads plus a
receipt. The [settings preview](repository-settings.md#enable-immutable-releases-after-rehearsal)
rechecks the files before any separately reviewed activation. Never use a
simulated approval or inventory as release evidence.

## Controlled results

| Gate | Failure required and observed | Recovery observed |
| --- | --- | --- |
| PR selection and gate | Missing classification, stale SHA, failed, skipped, absent or cancelled required work failed. A local-only decision without patch records failed on maintenance. | A routine internal code PR required local QA. Adding successful records satisfied the patch gate. A fork selected read-only full CI. Intentional exclusions passed. |
| Candidate dispatch | Wrong SHA on a documentation-only checkout failed. A PR, mixed attempts or missing guide, DocC or patch checks failed preflight. | The matching SHA selected the full suite with both documentation jobs. Only one complete successful dispatch attempt on the selected branch and commit passed. |
| Forward-ports | 1.1.0 failed without its own reviewed regression result. A new fix after review invalidated the audit. | The 1.0.1 patch proceeded with both ports tracked. A result for the exact 1.1.0 candidate cleared only that deadline. The 1.2.0 obligation stayed open. |
| Preparation and qualification | Once the patch used synthetic build 6, the same proposed build for 1.1 failed. Removing required recovery checks failed review. | A fresh inventory and an unused build are required. The patch with recovery refusal and fresh reopen evidence passed the simulated review. |
| Approval | Silence, refusal, revocation, changed files or a different CI attempt blocked publication. | The CLI and Codex fixture decisions identified the same candidate, digests and obligations. Only an explicit matching affirmative decision passed. |
| Draft and publication | An interruption after two uploads left the draft private and no tag. The promotion response was lost. Replaced uploads and tag conflicts stopped progress. | Retry transferred only missing bytes. Readback found one draft, one promotion and five matching downloads. The separate older backport retained 1.1.0 as Latest. |
| Public installation | A different trusted signer, malformed metadata, invalid framework signature or changed download failed. | Two fresh consumers verified the expected version, edit, Undo, Redo and reopen. |
| Website | Broken deep links, a missing search record and an unexpected Latest kept the handoff incomplete. | Retrying only the site check preserved the previous verified release. Numbered 1.0.2 and Latest 1.1.0 passed together. Unfinished ports stayed on the checklist. |
| Settings | Without a rehearsal or after a retained file changed, activation failed. Stale intake plans and conflicting policy observations failed. | The verified download set yielded one proposed change, enabling release immutability. See [M18](https://github.com/Folio-Suite/UndoKit/issues/155) for the live decision and readback. |

The retained example used synthetic source
`e6b0a8eee50481e9023f2fbf18014fb3bab2cf61` and rehearsal receipt SHA-256
`f14a086e1da4804f2b024c0dce301c31e6fd91820d827b503d6b4d21342b18c5`.
Each new run has independent fixture identities.

## Live evidence

These are PR runs. Elapsed time covers the first dependency start through the
last dependency finish. Runner minutes sum completed dependency durations
excluding skips and the gate. A full PR runs classification, maintenance,
native iOS and both package configurations. Maintenance targets add records.
Separate prose, DocC and guides were skipped on these full PRs.

| PR and head | Result | Elapsed | Runner minutes |
| --- | --- | ---: | ---: |
| [#171](https://github.com/Folio-Suite/UndoKit/actions/runs/49171607101/job/151263564561) `05e573c` | Prose and classification passed. All other dependencies skipped. | 13s | 0.18 |
| [#170](https://github.com/Folio-Suite/UndoKit/actions/runs/49170678672/job/151271572211) `9a475d1` | Full main PR passed. Records skipped. | 32m 23s | 88.48 |
| [#169](https://github.com/Folio-Suite/UndoKit/actions/runs/49166010692/job/151261581795) `ee7083d`, attempt 2 | Full maintenance PR. Release consumer failed with CoreSimulator 405. Gate failed. | 47m 03s | 60.20 |
| [#174](https://github.com/Folio-Suite/UndoKit/actions/runs/49172783491/job/151281178791) `0dfa0c1` | Full maintenance PR and records passed. | 41m 17s | 77.92 |

[Both protected branches](https://github.com/Folio-Suite/UndoKit/issues/146#issuecomment-7683494489)
accepted current PRs. The [ruleset](https://github.com/Folio-Suite/UndoKit/rules/29436522)
and both effective rule lists required GitHub Actions' `UndoKit CI` (app 15368),
a current PR and resolved discussions. They allowed zero required peer approvals
and no bypass, force push or deletion. GitHub recorded passing merge rule
evaluations 5792467948 and 5791095044. A controlled replay of #169 and #174
job results against the required gate failed with an unsuccessful or missing
package and passed with the corrected result. The failed run preceded enforcement.

The organization page showed first-time approval. The repository API required
all external contributors. The approved intake changes added four labels,
updated four descriptions and opened 1.0.1 and 1.1.0 without assigning issues.
The second comparison showed zero intake, fork or branch changes.

The signed [1.0.0 release](https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.0)
at `e77cb0969bf62cac0e577af2b0f3a1b15a92c132` passed a fresh read-only check.
The annotated tag object was `14bb12cbdafdafdddc2f6682aa9b417e93a99b52`.
All five downloads, strict signature, publisher identity and timestamp matched.
The 15 release-note links and GitHub Latest returned HTTP 200. The three
sampled DocC topics and both search files matched the released archive.
Both fresh consumers reopened with `alpha-beta`, three receipts and one loaded
runtime each in Release on arm64 macOS 27.2.1 (26B131) with Xcode 27.2
(27B52) and Swift 6.4.2. The same toolchain ran Debug and Release patch
consumers at the maintenance revision above against the 1.0.0 baseline.
Both SwiftPM and native clients passed on the Mac and iOS 27.2 simulator
(24B8117). Both temporary devices were deleted. The hosted failure's
shutdown trigger remains unknown. HTTP checks passed for
[1.0.0](https://foliosuite.dev/UndoKit/versions/1.0.0/documentation/undokit/)
and [Latest](https://foliosuite.dev/documentation/undokit/). Browser checks
covered installation guidance, filtering for HistorySession, symbol navigation,
switching versions and direct refresh.

## Hosted follow-up

The December 13 fork result above came from a controlled fixture. On
December 16, the maintainer [closed M08](https://github.com/Folio-Suite/UndoKit/issues/145#issuecomment-7794291102)
with evidence from a routine Swift PR, a production fix and a gate replay.
The [waiver](../testing.md#hosted-acceptance) covers only the live fork
observation. The [simulator follow-up](https://github.com/Folio-Suite/UndoKit/issues/172)
records a successful maintenance run with the updated runner in
[#181](https://github.com/Folio-Suite/UndoKit/pull/181).

## Remaining live work

These steps describe the release work outstanding at the December 13 rehearsal.

- Before the first real release, check the [support registry](../support.md),
  [repository controls](repository-settings.md) including effective immutability,
  milestone, release inventory, publisher and [port audit](forward-port-audit.md).
  Obtain the [full candidate check](../testing.md#full-candidate-check).
  Track the [documentation-only dispatch observations](../testing.md#hosted-acceptance)
  in [#137](https://github.com/Folio-Suite/UndoKit/issues/137).
  No fixture or PR can qualify a version.
- The release maintainer owns [qualification](qualification.md), including
  manual runtime checks and any explicit scope limits, and the
  [exact decision](release-approval.md). Resume [publication](publication.md)
  only with that evidence and unchanged bytes. On mismatch stop and requalify.
- Verify [signed public downloads and clean installations](public-install.md)
  for that actual version. The website maintainer owns deployment. Verify the
  [handoff](website-handoff.md), numbered site and intended Latest separately.
  Follow the [withdrawal procedure](../release-preparation.md#verify-the-public-release-and-handle-failures)
  for a defective release. Keep unfinished forward-ports open.
