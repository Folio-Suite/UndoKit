<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Bootstrap the 1.0 maintenance branch

Use this procedure for [M09](https://github.com/Folio-Suite/UndoKit/issues/146).
Use a complete checkout of `Folio-Suite/UndoKit` with current upstream refs
and the maintainer's trusted SSH signing key configured for Git verification.
The [1.0.0 release](https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.0)
is the approved branch cut, framework build 5.

## Verify the branch cut

```sh
git verify-tag refs/tags/1.0.0
git rev-parse refs/tags/1.0.0 'refs/tags/1.0.0^{commit}'
git show 'refs/tags/1.0.0^{commit}:Project.xcconfig'
git ls-remote --exit-code origin refs/heads/maintenance/1.0
```

The expected tag object is `14bb12cbdafdafdddc2f6682aa9b417e93a99b52` and
the expected commit is `e77cb0969bf62cac0e577af2b0f3a1b15a92c132`.
The signed tag names the [approval record](https://github.com/Folio-Suite/UndoKit/issues/92#issuecomment-7647164784).
Record the signature verification, both Git identities and the observed
remote ref. The remote query exits `2` when the ref is absent. Resolve any
other lookup failure before deciding whether a branch exists.

If the remote branch is absent, create `maintenance/1.0` at the verified
commit and read back its ref before preparing the PR. If it already points
there, use the existing branch. If it has advanced, inspect the commits and
review record against the signed cut. Stop on conflicting or unexplained
history and preserve the observed ref for maintainer review.

## Prepare and verify the two PRs

Run the [bootstrap tool](../../scripts/maintenance/bootstrap.rb) from a
trusted checkout of `main`. Export into an existing empty directory. The tool
uses the reviewed M01 and M04–M08 files at
`4c4e236b79193fa92f7ec53690b4ce0c71b9c16d`, and the reviewed M02/M03 inputs
and shared workflow and script guide at `f08da13bea86d056a4c35b924bb51b5025056bd6`.
The export includes 41 files. It removes the initial pending marker, the
M10/M11 fixture calls in the workflow and their entries in the script guide.
Use infrastructure PRs targeting each line.

```sh
bootstrap_script="$PWD/scripts/maintenance/bootstrap.rb"
export_dir=$(mktemp -d)
ruby "$bootstrap_script" export --output "$export_dir"
```

Copy the contents, including `.github`, into a clean topic checkout at
the verified cut. Review the staged diff and commit the infrastructure
change. From that checkout, run the following checks against the committed
PR head. Run them again on the resulting merge commit after landing.

```sh
bootstrap_head=$(git rev-parse HEAD)
ruby "$bootstrap_script" check --head "$bootstrap_head"
git diff --check refs/tags/1.0.0 "$bootstrap_head"
git diff --stat refs/tags/1.0.0 "$bootstrap_head"
```

Review the full 1.0 diff. The tool checks ancestry, paths touched in each
commit and the final paths, file contents and executable modes. The published
framework, package and Xcode project, API inventories, history fixtures and
1.1 design work are outside the export. `main` stays the trusted source for
the classifier, final CI decision, release line registry and patch checks.

In the `main` PR, remove only `pendingBranchCreation` from the 1.0 entry
when recording the verified cut. Keep the initial commit, published version,
build and next target. While `origin/maintenance/1.0` still points at the cut,
use a fresh [GitHub release inventory](../release-preparation.md#validate-a-line-snapshot)
to verify the proposed registry against its previous reviewed version.
Save the prior registry outside the checkout as `previous_lines` before
running the command.

```sh
ruby scripts/maintenance/release-lines.rb --releases "$release_inventory" \
  --previous "$previous_lines" --target-branch maintenance/1.0
```

Retain that result as cut evidence. Once the maintenance PR advances the
branch, validate the current registry and approved ancestry without
`--previous`. While the marker is active on `main`, CI can qualify the
infrastructure PR against the published inventories and distinguish it
from production work. Wait until both PRs and the effective protection
are verified before accepting a production fix.

## Qualify and review activation

On each target, record the infrastructure PR and its current head, checked-out
merge commit, passing `UndoKit CI` check link and GitHub Actions run ID and
attempt. Document the [lightweight and full selections](../testing.md#hosted-acceptance)
and local QA for each case. After an update, verify the replacement check
belongs to the new head. The reviewed workflow has no push trigger. Historical
merge runs predate that decision.
Exercise a selected job failure or controlled equivalent and record the failed
aggregate decision, blocked merge and corrected result. The
[workflow fixtures](../../scripts/maintenance/ci-workflow_test.rb) exercise
selection and the [gate tests](../../scripts/maintenance/ci-gate_test.rb)
check the aggregate decision with controlled inputs. Check live mergeability
against the actual rule and latest PR check when enforcement is active.

From the reviewed `main` commit, capture separate
[settings previews](repository-settings.md) for intake, branch rules and fork
approvals. Review and retain the exact previews and activation order with
the maintainer. The branch preview uses passing PR runs for both targets.
Keep the existing CI requirements during the transition and verify the new
result on each target before requiring it. Record the source `main` commit
and input hashes from the reviewed preview. Release immutability is handled
by [M18](https://github.com/Folio-Suite/UndoKit/issues/155).

After applying the reviewed stages, read back the effective rules for
`main` and `maintenance/1.0`. Verify up-to-date PRs, the `UndoKit CI` result
from GitHub Actions, resolved discussions and zero required peer approvals.
Verify direct pushes, force pushes and deletion are blocked and the bypass
list is empty. Read both the repository and inherited fork workflow approval
policies and verify that all external contributors need approval. Verify
the issue templates use the managed work-type and triage labels and the
open milestone plan matches the [release targets](../../.github/repository/release-lines.json)
on reviewed `main`. The initial bootstrap targeted `1.0.1` and `1.1.0`.
Retain readback evidence for existing issue state, individual scheduling
decisions and unrelated settings that were preserved.

## Recover and check drift

If CI or activation fails partway, save the current refs, run IDs, exact
preview and API readback. Refresh the GitHub snapshot and identify the
last reviewed `main` commit that supplied the working settings. Correct
workflow or registry changes through a reviewed PR and demonstrate the
passing check again on each affected target. Use a fresh preview from the
last reviewed working configuration before applying a settings recovery.
Review the exact recovery with the maintainer, especially if a required
check is blocking a corrective PR.

After recovery, run `ruby scripts/repository/settings.rb check` for intake
and repeat the stage-specific drift checks from the trusted checkout.

```sh
ruby scripts/repository/settings.rb check --activate branch-rules
ruby scripts/repository/settings.rb check --activate fork-approvals
```

Record any inherited controls and confirm the applicable previews have
empty `changes` arrays. Retain the fresh results, effective rule readbacks,
corrected check links and final branch ancestry in the M09 evidence.

## Rehearsal evidence

- The maintainer's configured SSH trust verified the signed `1.0.0` tag
  at the expected object and commit with the ED25519 key fingerprint
  `SHA256:ABsLZn9ijwXHtluvWlcBqpOY3qhrmW5q9Wt9PZiBy/g`. The remote
  `maintenance/1.0` ref was absent at the read. The local branch pointed
  at the signed cut and the release-line transition passed with the
  previous registry in an isolated checkout.
- Local signed topic `c822389d7adf9f78ae166b96cbcf1ec5ac7ce0ba` passed
  the export and committed diff check for all 41 paths. The production
  records check reported `No production change` and the classifier selected
  full CI. The release line, intake, settings, forward-port, workflow and
  CI gate fixtures passed 52 tests and 564 assertions. The bootstrap CLI
  fixtures passed 7 tests and 49 assertions.
- On the local topic, a controlled full maintenance plan kept classification,
  maintenance, package and iOS successful and the prose, DocC and guide jobs
  deliberately skipped. Setting the production records job to `failure`
  returned exit 1. Changing only that result to `success` returned exit 0.
- The reviewed settings source for the rehearsal was `main` commit
  `f08da13bea86d056a4c35b924bb51b5025056bd6`. The historical successful
  main-target CI run covered PR #158 head
  `a53b59ecd99d16bac256b7db67da0818e02de301`.
  [GitHub Actions run](https://github.com/Folio-Suite/UndoKit/actions/runs/49062547509)
- The live read observed `main` with `protected: false` and the repository
  fork approval policy set to `first_time_contributors`. The organization
  approval policy lookup returned HTTP 403. Effective inherited policy and
  a complete settings preview still require authorized read access.
- Live acceptance remains open for the two bootstrap PRs, their current
  checks, the reviewed settings activation, a blocked and corrected merge,
  and final policy readback and drift checks.
