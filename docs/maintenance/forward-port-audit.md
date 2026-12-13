<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Audit forward-ports for a release candidate

Use the audit during qualification and again immediately before publication.
The candidate's exact version, branch tip and committed marketing version must
agree with the reviewed release lines on `main`. An audit of a maintenance
patch lists obligations to newer lines. An audit of a newer line requires
reviewed evidence for the fixes due on that line.

## Collect the source history

Use the audit code from reviewed `main` and a complete Git checkout with
fresh protected branch refs and tags from `Folio-Suite/UndoKit`. Collect the
[GitHub release inventory](../release-preparation.md#validate-a-line-snapshot)
and verify the published tag signatures against trusted keys. The audit
checks the release registry, GitHub release inventory and annotated tag
identities. It follows each applicable maintenance branch's first-parent
history from its approved start, including commits beyond the latest verified
stable tag. Use the production PR review to verify that every fixed issue in a
merge has its own [maintenance record](forward-ports.md).

A source record belongs to the maintenance branch that landed the fix. Use
its original commit and path even if the candidate branch has no copy.
Deleting or changing a record leaves the original in the report and blocks
the audit. Restore missing refs, tags or branch setup before retrying an
incomplete audit.

The report retains the earliest verified stable tag containing each fix, or
a null `publishedIn` while the fix awaits a patch. It lists each destination
with its own deadline and issue. When a cut creates another destination for
pending work, preserve the original deadline and add a reviewed amendment
for the new one. The audit also checks for omitted intervening destinations.
Each recorded deadline must match the reviewed target or a verified stable
release on its line. When the last tracked destination enters qualification,
check its successor independently, even if the branches share the fix.
An amendment must preserve the exact initial deadline for the new line.
Use reviewed evidence of inapplicability when no implementation is needed.

## Retain the reviewed evidence

Keep a review packet outside the candidate checkout. It is a JSON object
with `schemaVersion: 1`, a `results` array and an `amendments` array. Both
arrays may be empty. Preserve each destination's reviewed result with its
own qualification records. Results for one destination leave other
destinations pending in the report.

A result identifies the original obligation using `sourceLine`,
`sourceIssue`, `sourceCommit` and `requiredBy`. Copy `regression` from
the source record or amendment exactly. For a record marked unaffected,
use its recorded reason in `regression`. The `case` names the test,
manual procedure or reviewed exception. Use `mapping` to show how that
case exercises the original regression or supports the exception. For
[#127](https://github.com/Folio-Suite/UndoKit/issues/127), the reviewer
checks that ordinary edits remain blocked after both Discard and
reconciliation of an unsupported Draft Journal and verifies that the
host state and receipts remain unchanged. A renamed test or different
implementation can supply that evidence.

For example, a reviewed result can have this shape.

```json
{
  "sourceLine": "1.0",
  "sourceIssue": 127,
  "sourceCommit": "0123456789abcdef0123456789abcdef01234567",
  "requiredBy": "1.1.0",
  "candidateVersion": "1.1.0",
  "kind": "test",
  "regression": "Refuse ordinary edits after discardDraft() or reconcile() with an unsupported Draft Journal. Verify unchanged host state and receipts.",
  "case": "blockedEditsAfterUnsupportedJournalRecovery",
  "mapping": "The renamed scenario exercises both recovery paths and checks host state and receipts before and after the attempted edit.",
  "submittedBy": "test-operator",
  "reviewedBy": "release-reviewer",
  "review": "https://example.invalid/qualification-review",
  "evidence": {
    "path": "evidence/127-1.1.0.json",
    "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  }
}
```

The evidence path is relative to the review packet directory. Retain a
JSON receipt with these fields and record the receipt's SHA-256.

| Field | Content |
| --- | --- |
| `schemaVersion` | `1` |
| `candidate` | Exactly `branch`, `version` and full `commit` for the tested candidate |
| `obligation` | Exactly `sourceLine`, `sourceIssue`, `sourceCommit`, `requiredBy`, `regression` and `case` from the reviewed result |
| `status` | `passed` for a passing `test` or `manual` result. `inapplicable` for an independently reviewed `inapplicable` result |
| `observation` | What the operator observed for that regression or the grounds for branch-specific inapplicability |
| `artifact` | A retained test run, manual procedure and observations, or reviewed exception reference |

The reviewer verifies the retained artifact, the actual result of the named
case and the mapping to the regression. The CLI verifies the local receipt's
digest, its identity and the reviewed packet's structure. Review and artifact
references are retained for human verification. A skipped case, an issue state
or milestone, and general CI success leave the regression unresolved.

An amendment adds an independent destination. Provide `sourceLine`,
`sourceIssue`, `sourceCommit`, the exact `requiredBy`, a distinct tracking
`issue`, the `regression`, the `reason` for the addition, and the three
review fields `submittedBy`, `reviewedBy` and `review`. Preserve the
original entries and their deadlines. Use a separate result for the new
destination. Keep security-related packets, evidence and reports under
[private reporting controls](../../SECURITY.md) and use the original opaque
issue and regression references.

## Audit and recheck

Run the same reviewed tool against the source repository at both points.
The default ref namespace is `refs/remotes/origin`. Use `--ref-prefix
refs/heads` for local fixture histories.

```sh
ruby scripts/release/forward-port-audit.rb audit \
  --root "$SOURCE" --branch "$BRANCH" --version "$VERSION" --commit "$CANDIDATE_SHA" \
  --releases "$RELEASE_INVENTORY" --reviews "$REVIEW_PACKET" > "$AUDIT_REPORT"
```

Inspect the report and retain the passing JSON with the release approval.
Refresh the GitHub inventory, tags and protected refs immediately before
publication, then check the retained approval against the new audit.

```sh
ruby scripts/release/forward-port-audit.rb recheck \
  --root "$SOURCE" --branch "$BRANCH" --version "$VERSION" --commit "$CANDIDATE_SHA" \
  --releases "$RELEASE_INVENTORY" --reviews "$REVIEW_PACKET" \
  --approved-report "$APPROVED_AUDIT_REPORT" > "$PUBLICATION_AUDIT_REPORT"
```

Exit 0 means the forward-port check passed. Exit 1 identifies a blocked
obligation or an audit whose candidate, tag identities, source fixes or
evidence differ from the approved report. Exit 2 identifies incomplete
inputs or source history. Stop publication on either error. For a newly
merged fix, update the evidence for the affected destination and obtain
approval of the updated audit before continuing.

Run `ruby scripts/release/forward-port-audit_test.rb` to exercise the CLI
against temporary Git histories and review receipts.
