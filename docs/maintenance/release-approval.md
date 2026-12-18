<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Approve an exact release

Use the same local command for a direct maintainer decision and a
Codex-assisted decision. Run the tooling from reviewed `main`. Keep the
[preparation state](candidate-preparation.md), its original clean source
checkout, signed candidate, review packet and [frozen package](../documentation-site.md#freeze-the-five-release-assets).
Refresh the source refs, published tags and [forward-port evidence](forward-port-audit.md).
Check the signed tags independently. Only the maintainer can authorize publication.

## Present the candidate

Use the original preparation directory for `STATE`, the directory containing
`inventory.json` for `PACKAGE` and the independently retained inventory digest
for `INVENTORY_SHA256`. Put the exact proposed public release notes in
`NOTES`. Include the Xcode version, build number and Apple Swift version from
the candidate’s qualification summary. Pass `--latest yes` when advancing Latest or `--latest no` for an
older exception. Include `--issue NUMBER` only when proposing to record the
decision on a specific public UndoKit issue. Keep the arguments identical
throughout review and verification.

```sh
approval=(ruby scripts/release/approval.rb)
inputs=(--state "$STATE" --package "$PACKAGE" --inventory-sha256 "$INVENTORY_SHA256"
        --notes "$NOTES" --latest yes)
"${approval[@]}" review "${inputs[@]}"
```

Review the proposed version, build, branch, source, candidate ID, release
notes, tag and Latest designation. Read the fixes, future obligations, CI run
and attempt, qualification results and limitations. Compare all five names
and hashes with the retained inventory. Keep the full review private.
The review digest covers the release plan and previous decision, if any.

**Stop for an explicit decision.** In Codex, present these details and the
review digest to the maintainer. Never infer assent from silence, a general
instruction to proceed, PR review, issue state, a publisher certificate or
passing tests. Approval of a public comment is a separate decision.

## Record the decision

Use `approve` only for an explicit decision to publish the presented candidate
with its listed limitations and public changes. Use `refuse` for a refusal.
Use channel `cli` for a direct decision and `codex` for a decision relayed
through Codex. The evidence reference must identify the actual decision,
either a private receipt (`urn:uuid:` followed by its lowercase UUID) or the
permalink of the maintainer's decision comment on an UndoKit issue. Keep the
receipt private. Never include conversation text, key material or private reports.

```sh
"${approval[@]}" decide "${inputs[@]}" --review-sha256 "$REVIEW_SHA256" \
  --channel "$CHANNEL" --approver ctwelve --decision "$DECISION" --evidence "$REFERENCE"
```

The tool records the time in UTC, release plan, channel, approver, decision
and reference in an owner-only file under `$STATE/decisions/`. It retains
hashes of the notes and preflight evidence. Save the returned `recordSHA256`
independently with the release evidence. The local record is an attestation
on the trusted maintainer machine. Independently verify the identity and
receipt before promotion. It provides no cryptographic proof of who typed
the decision. Keep this directory private and intact.

Retrying identical arguments returns the existing decision. Obtain a new
review digest for a later decision. A refusal blocks promotion, including
attempts to reuse an earlier approval. Preserve the numbered records together
with `$STATE/decision-head.sha256`. A missing record, broken predecessor
hash or mismatched head stops verification. Restore the complete retained
history before continuing.

## Verify before publication

Refresh refs and tags again. Immediately before beginning publication,
use the latest decision's independently retained digest and the original inputs.

```sh
"${approval[@]}" verify "${inputs[@]}" --record-sha256 "$RECORD_SHA256"
```

Continue only on success with `status` equal to `approved`. Verification
rechecks the signed candidate, frozen assets, CI, branch tips, milestone,
published inventory, build availability and obligations. It checks the
runtime metadata, waivers and required recovery profile against policy.
Inspect private receipts and observations during qualification. Approval
uses the frozen public report and does not rerun device tests. A new observation
time alone is harmless. Changed notes, public targets or evidence require
review again. If the prepared inputs have changed, prepare and qualify a
fresh candidate. Preserve the old records. The command never creates a tag,
draft, release or deployment. Only after explicit approval, use the
[publication command](publication.md) with the same inputs and decision digest.
If publication has already started, resume there. The standalone approval
check rejects an existing version tag.

## Optional public entry

Only use this path for a public issue included in the decision. Generate
and inspect the proposed public body and destination privately.

```sh
"${approval[@]}" entry "${inputs[@]}" --record-sha256 "$RECORD_SHA256"
```

Obtain separate authorization to post this exact entry under the maintainer's
GitHub identity. Only then use its `entrySHA256` with the same inputs.

```sh
"${approval[@]}" post "${inputs[@]}" --record-sha256 "$RECORD_SHA256" \
  --confirm-entry-sha256 "$ENTRY_SHA256"
```

The public entry lists approved identities and hashes. It omits private
evidence references, notes, issue details and conversations. After a timeout
retry the same command. The tool checks existing comments and retains a local
post intent. If the earlier result remains uncertain, inspect the issue and
reconcile it manually. Do not remove the intent to force another post.
