<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Track a production fix

Read the [release lines](../../.github/repository/release-lines.json) on
`main` and follow the [release guide](../release-preparation.md). In the PR
to the maintenance branch, add one UTF-8 JSON file per production issue at
`.github/maintenance/<line>/<issue>.json`. Keep these records unchanged.
They preserve the obligations known when the fix landed.

For example, `.github/maintenance/1.0/127.json` can reuse
[issue 130](https://github.com/Folio-Suite/UndoKit/issues/130) to track
[issue 127](https://github.com/Folio-Suite/UndoKit/issues/127).

```json
{
  "line": "1.0",
  "issue": 127,
  "forward_ports": [
    {
      "required_by": "1.1.0",
      "issue": 130,
      "regression": "Refuse ordinary edits after discardDraft() or reconcile() with an unsupported Draft Journal. Verify unchanged host state and receipts."
    }
  ]
}
```

Include one entry for the exact target version of each newer supported,
qualifying or development line. Use positive issue numbers from
`Folio-Suite/UndoKit`. Keep the 1.1.0 deadline when 1.1 enters qualification.
For a new 1.0 fix while 1.1 qualifies and 1.2 is in development, add a
second entry with `required_by` set to `1.2.0` and its own tracking issue.
For an unaffected destination replace `issue` and `regression` with
`unaffected` (the reason) and `evidence` (a verifiable test or review
reference). No other exemption applies.

Reviewers must check that each change has a record, linked work covers
the regression, and the evidence supports each exception. A patch can ship
with tracked work pending. Each destination needs its own proof before
release. Closing the issue alone supplies no proof.

For [private reports](../../SECURITY.md), use private tracking for every
destination. Replace all issue numbers (including the filename stem) and
regression descriptions with opaque references of the form `SEC-` followed
by 16 lowercase hexadecimal digits. Use separate random identifiers for
each issue and test. Keep the mapping, security details and verification
private. CI checks only the shape and distinct issue references. The
maintainer must verify each private reference before merge.

## Run the check

Use a trusted checkout of `main` for both the validator and release lines.
Supply the candidate repository and full commit IDs. For PRs use the merge
base and head. For ordinary pushes use the before and after commits.
Authenticate the GitHub CLI with read access to issues.

Only manual candidate runs use `--candidate` on an already merged tip.
They check its recorded destinations and links without adding deadlines
from later branch cuts. PRs and pushes require every current destination.
Use the [candidate audit](forward-port-audit.md) to check the complete
history and later obligations during qualification and again at publication.

```sh
ruby scripts/maintenance/forward-ports.rb --root "$CANDIDATE" \
  --base "$BASE" --head "$HEAD_SHA" --branch maintenance/1.0 \
  --lines .github/repository/release-lines.json
ruby scripts/maintenance/forward-ports_test.rb
```

The validator reads committed paths on both sides, including removals.
Tooling, documentation, tests, examples, branch setup and standalone
version/build bumps need no invented issue. A mixed change still requires
tracking for production code. An inactive line requires a reviewed exact
backport target and approval on `main`. Reviewers check that the scope
matches that approval. The CLI exits 0 on success, 1 for a rejected change
and 2 for an incomplete check. Restore Git history or issue access and
rerun an incomplete check before merging.
