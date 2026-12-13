<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Reserve full hosted CI for changes that need independent verification

Accepted on 2026-12-13 in [#145](https://github.com/Folio-Suite/UndoKit/issues/145).
The maintainer can run product tests locally while hosted Mac capacity is
scarce. Repeating the same suite on every internal revision and merge delays
review. At release time we need independent evidence that all required
checks passed together on the exact commit we intend to ship.

## Pull requests

Keep one GitHub Actions result, **UndoKit CI**, for every PR into `main` or
`maintenance/*`. Use reviewed policy from `main` to select work and verify
the result. For recognized internal changes the maintainer reviews local
evidence for the proposed revision. Linux checks the selection, relevant
prose and, on maintenance branches, production records. External or uncertain
changes and release infrastructure require the full hosted suite. A new
revision replaces the previous PR run. Pushes and merges add no second run.

The [selection rules](../testing.md#ci-decisions) determine what a passing
result proves. The [branch rules](../maintenance/repository-settings.md)
require separate activation and readback. Local review remains essential
even when GitHub reports success.

## Releases

Every version and build, including a documentation-only change, requires
a [candidate dispatch](../testing.md#full-candidate-check) on the selected
branch and exact source commit. Require the full suite, DocC and executable
guides together in one successful attempt. A PR result cannot qualify a
candidate. Keep [runtime qualification](0008-os-behavioral-qualification.md),
local signing and explicit approval of the exact candidate and five assets
as separate decisions.
