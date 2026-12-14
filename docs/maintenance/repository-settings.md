<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Repository settings

Run the settings CLI locally from a trusted checkout of the reviewed `main`
revision. Use Ruby 2.6 or newer and an authenticated GitHub CLI with
`gh api --paginate --slurp` support. The expected GitHub origin is
`Folio-Suite/UndoKit`. Keep administrative credentials in local `gh`
authentication and out of pull request workflows.

The account needs repository administration access. The CLI also reads the
organization fork-approval policy, which requires organization Administration
read for a fine-grained credential or `admin:org` for a classic OAuth token.
An HTTP 403 or 404 on that endpoint means the settings snapshot is unverified.
Have an organization administrator run the review with authorized local access.
Applying changes also requires repository Administration write for the three
controls, and Issues write for labels and milestones. [GitHub Actions permissions](https://docs.github.com/en/rest/actions/permissions#get-fork-pr-contributor-approval-permissions-for-an-organization)

## Check, review and apply

The default commands reconcile the [standard labels](../../.github/repository/labels.json)
and [open milestone plan](../../.github/repository/milestones.json). Milestone
dates, closed milestones, unrelated labels and unrelated rulesets are preserved.
If a planned open milestone is already closed, correct the plan before applying.

```sh
ruby scripts/repository/settings.rb check
ruby scripts/repository/settings.rb preview > "$REVIEWED_PLAN"
ruby scripts/repository/settings.rb apply --plan "$REVIEWED_PLAN"
```

Set `REVIEWED_PLAN` to a local JSON file outside the checkout. `check` and
`preview` only read GitHub. `check` exits `0` when the selected settings match,
`1` for drift and `2` when prerequisites or verification fail. Review the
repository and ID, every old and new value, the prerequisites and blockers, and
the inherited rules and policies before authorizing an apply. The preview also
reports the observed and desired settings for all three activation stages.

`apply` derives the same preview again from GitHub and the exact reviewed inputs
before its first write. It reads the managed settings back and reports any drift.
If a write fails or is rate-limited, earlier writes may have succeeded. Once the
API is available, generate and review a fresh preview of the same scope to resume.
Reusing the prior preview after any partial success is rejected as stale.

## Activate the controls separately

Use a separate reviewed preview for each activation. [Branch and Actions settings](https://github.com/Folio-Suite/UndoKit/issues/146)

```sh
ruby scripts/repository/settings.rb preview --activate branch-rules \
  --ci-run "$MAIN_PR_RUN" --ci-run "$MAINTENANCE_PR_RUN" > "$REVIEWED_PLAN"
ruby scripts/repository/settings.rb preview --activate fork-approvals > "$REVIEWED_PLAN"
```

Capture each successful pull request workflow run ID from the review on its
target branch. The CLI verifies a successful `UndoKit CI` job from the GitHub
Actions app for every active branch in the [release line plan](../../.github/repository/release-lines.json).
Use the latest PR revision. The run, its gate job, the check and the linked
PR must agree on the head SHA. The job must belong to that run and attempt.
Record the checked merge commit separately from the PR head.
After merge, a run can lose its PR link. The preview accepts a single merged
PR matching the internal head repository, branch and exact commit, and reads
its target from that PR. Missing or ambiguous evidence leaves activation blocked.
The [CI decision](../testing.md#ci-decisions) permits local QA for routine
internal changes. Release preparation independently requires candidate CI.
Before activation, also verify the [hosted acceptance cases](../testing.md#hosted-acceptance)
on the rollout tickets. A successful preview alone cannot demonstrate
live merge blocking. The [desired ruleset](../../.github/repository/settings.json)
covers `main` and
`maintenance/*`. It requires up-to-date PRs, resolved discussions and the one
aggregate check. It prevents force pushes and branch deletion, with zero
required peer approvals and an empty bypass list. The planned fork policy
requires workflow approval for all external contributors. Verify effective
rules on both branches and read back inherited settings after activation.

## Enable immutable releases after rehearsal

Use the verified release rehearsal and review the settings preview with the
maintainer. [Release rehearsal](https://github.com/Folio-Suite/UndoKit/issues/154), [activation](https://github.com/Folio-Suite/UndoKit/issues/155)

```sh
ruby scripts/repository/settings.rb preview --activate immutable-releases \
  --draft-readiness "$REHEARSAL_RECORD" > "$REVIEWED_PLAN"
```

The local rehearsal record for this command is a JSON object. It uses
`schemaVersion` `1`, `repository` `Folio-Suite/UndoKit`, `version` as a plain
MAJOR.MINOR.PATCH string, `buildNumber` as a positive integer string,
`draftVerification` `passed` and `publicationSimulated` `true`. Its `assets`
object maps each exact filename to its lowercase SHA-256 digest. Keep the five
rehearsal assets next to the record.

- `UndoKit-<version>-build<build>.xcframework.zip`
- `SHA256SUMS`
- `UndoKit-<version>-manifest.json`
- `UndoKit-<version>-qualification.json`
- `UndoKit-<version>-documentation.tar.gz`

Use `unzip`, `gzip` and `tar` to verify archive integrity and list the expected
XCFramework and DocC entries. The CLI also verifies all five hashes and checks
the manifest and checksum sidecar against the framework archive.

The rehearsal qualification JSON uses `schemaVersion` `1`, `mode` `simulated`,
and `result` `passed`. Its `releaseVersion` and `frameworkBuildNumber` match the
rehearsal, and its `archiveSHA256` and `manifestSHA256` match the packaged ZIP
and manifest. Its `checks` object maps at least one named rehearsal check to
`passed`. Retain the full rehearsal report for review.
Enabling the setting affects future publication. [GitHub immutable releases](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases)

After each activation, repeat `preview --activate` for the same setting and
confirm an empty `changes` array. Inspect the effective inherited controls and
complete the live acceptance checks in the activation issue.

## Run the fixtures

```sh
ruby scripts/repository/settings_test.rb
```
