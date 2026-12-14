<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Publish or resume an approved release

Run this command on the maintainer's Mac from a trusted checkout of reviewed
`main`. **It can create a public signed tag and publish an immutable release.**
Use it only after [explicit approval](release-approval.md) of the exact release.
Keep the original source checkout, preparation state, review packet, notes,
frozen package and independently retained decision and inventory digests.
Refresh the source refs and published tags, and verify the maintainer's receipt.

Use one publishing account on one machine. A nonblocking file lock under
the user's home directory serializes local promotions across state directories.
A competing draft also stops publication. Coordinate with any other maintainers
before starting, since local locks cannot serialize different machines.

## Prerequisites

- Verify the repository's [immutable release policy](repository-settings.md#enable-immutable-releases-after-rehearsal).
  A disabled policy or an unreadable setting stops the command. Only enable
  it through [#155](https://github.com/Folio-Suite/UndoKit/issues/155)
  after the [rehearsal](https://github.com/Folio-Suite/UndoKit/issues/154).
- Use an authenticated GitHub CLI that can read the policy, release inventory,
  drafts and Actions evidence and write releases and assets. Git must have
  push access to `https://github.com/Folio-Suite/UndoKit.git`.
- Configure your trusted Git signing identity and verification policy for new
  repositories, including the allowed signers file for SSH signing. The command
  creates the signed annotated tag in a private bare repository under the
  preparation state. Keep this directory intact for retries.

## Run the command

Use the exact `inputs` array from the [approval procedure](release-approval.md#present-the-candidate).
Preserve `--issue` if the decision included one. The command does not post
the optional approval comment.

```sh
ruby scripts/release/publish.rb "${inputs[@]}" --record-sha256 "$RECORD_SHA256"
```

The command checks the current decision, candidate, five files, release lines,
milestone, published builds, obligations and [full candidate dispatch](../testing.md#full-candidate-check)
on the approved branch and commit. The run ID and attempt must match the
decision. It never requests a new run or rebuilds the candidate.

It creates a draft with the approved notes, uploads missing assets and checks
the downloaded bytes against the approved SHA-256 digests. It rechecks the
approval and draft before pushing the signed tag and again before publishing.
The tag can be public while the release is still a draft. The command explicitly
sets Latest according to the decision. An approved older fix such as 1.0.1
leaves 1.1.0 as Latest when that is the supported version.

Keep `$STATE/publication.json` with the private evidence. It records the last
completed step, candidate, approval digest, CI identity, draft ID, signed
tag object, verified asset digests and final release URL as these become
available. Require `verified publication` and a successful exit before
[public installation checks and the website handoff](../release-preparation.md#verify-the-public-release-and-handle-failures).

## Recover from interruption

Stop downstream work. Record the error alongside the private receipt. Inspect
GitHub for the version tag, release ID, draft status, assets and Latest.
Preserve all evidence and rerun the same command with the original inputs.

- A matching draft resumes with verified files intact. An unresolved creation
  request without a visible draft needs manual reconciliation. Never delete
  the receipt to force another request.
- If signing was interrupted, restore access to the trusted signing and
  verification tools. A retry verifies any retained signed object before use.
  A failed push records the observed `tagStatus` as `public`, `absent`,
  `changed` or `unverified`. Inspect the remote before continuing.
- If the tag is public, compare the exact object with `tagObject` and verify
  its signature and commit. The command accepts only the original object
  for that attempt. Do not force-push, move or delete a tag.
- If publication succeeded but the response was lost, the command verifies
  the public release, signed tag, all five downloads, immutability and Latest
  without another publication request. It never adds files to a public release.
- Stop on changed approval, CI, support, inventory or remote identities.
  Escalate discrepancies to the maintainer. Follow the
  [failure and withdrawal procedure](../release-preparation.md#verify-the-public-release-and-handle-failures)
  for a defective public release.

Run `ruby scripts/release/publish_test.rb` for isolated failure and recovery
fixtures. These use a synthetic signer, a local Git remote and a simulated
GitHub CLI. They do not qualify a release or test live permissions.
