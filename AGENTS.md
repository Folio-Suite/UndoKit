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

## Licensing

When adding or changing project-owned files, follow the copyright
and SPDX conventions in CONTRIBUTING.md under “Licensing”.
Preserve imported authorship and license terms.
