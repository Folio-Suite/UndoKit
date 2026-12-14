<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit agent guidance

## Agent skills

### Issue tracker

Issues and specs live in Folio-Suite/UndoKit GitHub Issues.
See `docs/agents/issue-tracker.md`.

### Triage labels

Use the default five-role triage vocabulary.
See `docs/agents/triage-labels.md`.

### Domain docs

UndoKit uses a single-context layout.
Before exploring or changing code, read `docs/agents/domain.md`.

## CI and review evidence

Follow the [CI decision](docs/testing.md#ci-decisions) for the target branch.
Record local commands, results, gaps and the tested revision in the PR.
Refresh the evidence on changes. For maintenance work include production
records and both patch consumer configurations when applicable. Reserve
candidate dispatch for release engineering. A passing PR check never
qualifies a release.
For rollout evidence use the [maintenance rehearsal](docs/maintenance/rehearsal.md).
Keep simulated outcomes separate from live observations. After publication,
verify [public installation](docs/maintenance/public-install.md) and the
[website handoff](docs/maintenance/website-handoff.md) independently.

## Licensing

When adding or changing project-owned files, follow the copyright
and SPDX conventions in CONTRIBUTING.md under “Licensing”.
Preserve imported authorship and license terms.

## Release decisions

Use the [release approval CLI](docs/maintenance/release-approval.md) for
Codex-assisted releases. Present the entire review, including the five hashes,
limitations, public changes and Latest designation. Stop for the maintainer's
explicit decision for that exact review. PR approval, certificate approval,
successful checks and general permission to work on tickets confer no release
authority. Record only the decision and its reference with `--channel codex`.
Keep reports and conversations private. Require separate authorization for the
exact public audit comment and verify the current decision before publication.
