<!--
SPDX-FileCopyrightText: 2026 Matt Pocock
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Triage labels

| Canonical role | Tracker label | Meaning |
| --- | --- | --- |
| needs-triage | needs-triage | Maintainer evaluation needed |
| needs-info | needs-info | Waiting for reporter information |
| ready-for-agent | ready-for-agent | Fully specified for agent implementation |
| ready-for-human | ready-for-human | Requires human implementation |
| wontfix | wontfix | Will not be actioned |

When a skill names a canonical role, use its mapped tracker label.

## Work type, urgency and release planning

The [managed labels](../../.github/repository/labels.json) cover the five
roles above, work type, release routing and priority. Preserve specialist
labels such as `accessibility` and `wayfinder:*` outside the managed set.

Use `priority:high` to request prompt attention. Interrupt planned work for
`priority:critical`. Use `release-blocker` when the named release cannot
ship until the issue is resolved. A high-priority fix might wait for the
next patch while a normal-priority compatibility check blocks a future minor.

Use one [milestone](../../.github/repository/milestones.json) per planned
exact version. Review the targets alongside the [release lines](../../.github/repository/release-lines.json)
before applying them. Close a milestone after publication. With
`preserveClosed`, a matching closed milestone stays closed even if a stale
plan still lists it as open. Correct the plan before synchronization.

### Example schedule

The versions and issue assignments below are illustrative.

| Work | Milestone | At publication of 1.0.1 |
| --- | --- | --- |
| [Production fix #127](https://github.com/Folio-Suite/UndoKit/issues/127) | `1.0.1` | Close the issue and milestone after verifying the patch. |
| [Forward-port #130](https://github.com/Folio-Suite/UndoKit/issues/130) | `1.1.0` | Leave open for its own regression check. |
| Unscheduled documentation suggestion | None | Leave in triage. |
| Historical release | `1.0.0` (closed) | Leave closed. |

Moving #130 to a later milestone cannot move its deadline. The
[maintenance record](../maintenance/forward-ports.md) retains the obligation
until the destination has its own reviewed evidence.

## Attribution

Adapted from [Matt Pocock's skill setup templates](https://github.com/mattpocock/skills).
See the retained [MIT notice](MATT-POCOCK-LICENSE).
