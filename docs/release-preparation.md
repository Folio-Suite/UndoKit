<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Preparing and publishing an UndoKit release

Use this procedure for stable releases and maintenance patches under the
[support policy](support.md). Preparation produces a fixed candidate for
qualification. Publication starts after explicit maintainer approval of that
candidate. The 1.0.0 approval is recorded at [R1](https://github.com/Folio-Suite/UndoKit/issues/92).

For a new candidate, start with the [local preparation command](maintenance/candidate-preparation.md).
Preview the release inputs, then prepare or resume the same candidate.
Keep the resulting evidence for qualification and the separate publication decision.

Signed preparation requires approved Apple Distribution publisher and certificate
details and protected access to the private key. The maintainer-approved publisher is
Justin Croonenberghs under team `FT9KDL728H`. The
[signing verification record](signing-identity.md) records the checked certificate
and actual secure-timestamp probe. Recheck availability, validity and approval
for each preparation. Use the approved Apple Distribution identity for the kit
and the host's own distribution identity for consumer app export.

The accepted contracts are [binary installation](https://github.com/Folio-Suite/UndoKit/issues/7#issuecomment-6104427419),
[release identity](https://github.com/Folio-Suite/UndoKit/issues/9), and
[public onboarding](https://github.com/Folio-Suite/UndoKit/issues/10#issuecomment-6104631432).
Qualification remains governed by [the acceptance gates](https://github.com/Folio-Suite/UndoKit/issues/8).

Start a new candidate with the [latest production Xcode](../CONTRIBUTING.md#build-and-validation).
Run `ruby scripts/check-toolchain.rb`. Record the Xcode version and build plus
Apple Swift version from that candidate in its release notes. Keep the full
compiler identities in the original provenance. If the source, producer or
documentation changes, assemble a new candidate and repeat the affected checks.
When verifying an earlier release, use its retained evidence.

## Maintain the release lines

Review changes to [release-lines.json](../.github/repository/release-lines.json)
on `main`. Each versioned line has an exact branch, state and, where work is
planned, a target version. Published lines record their latest stable version
and framework build. Maintenance branches record their original starting
commit. The next patch number in the registry is a planning target. The
maintainer still approves the work, timing and exact release candidate.

1. Bootstrap `maintenance/1.0` in [M09](https://github.com/Folio-Suite/UndoKit/issues/146).
   Verify the signed [`1.0.0` tag](https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.0)
   against the trusted signing key. It must peel to
   `e77cb0969bf62cac0e577af2b0f3a1b15a92c132`, framework build `5`. Create
   the protected branch at that exact commit and verify its ref and effective
   branch rules in GitHub. Follow the [bootstrap and activation procedure](maintenance/bootstrap.md).
   Remove `pendingBranchCreation` when recording the verified bootstrap.
2. At final qualification, record the chosen commit from `main` and cut the
   protected `maintenance/MAJOR.MINOR` branch directly at that commit. At the
   cut, verify the ref equals the approved commit and confirm effective rules
   and required checks before accepting changes. If a branch already exists
   at a different commit, stop and inspect the history and review record with
   the maintainer. Move the exact target version to the `qualifying` state
   and record the new development target on `main`. For example, `1.1.0`
   moves to `maintenance/1.1` while `main` advances to `1.2.0`.
3. Keep routine fixes on the supported line until stable publication. Verify
   the published version, tag, build and GitHub Latest selection. In one
   reviewed metadata change, mark the qualifying line as `supported`, record
   its publication and next patch target, and mark the previous supported
   line as `inactive`. Clear the inactive line's routine patch target.

A fix pending at the cut keeps its intended version and deadline. Move its
work to the qualification branch if the cut omitted it, then rerun the
regression on the eventual candidate. Check the same regression independently
on the new `main`. Link the evidence and track a forward-port for the new
target if the bug is present or the fix is missing there. A late 1.0 patch can
ship while 1.1 and 1.2 work is open. Each affected line must prove resolution
before its own release.

For an exceptional backport, the maintainer approves the inactive line,
exact patch version and scope in a review record before changes target the
branch. Record the patch in `targetVersion` and the trusted review reference
in `exceptionalBackportApproval`. Use a sanitized reference for private
security cases and follow the [private reporting procedure](../SECURITY.md).
Qualify and approve the patch separately. Record its published version and
build, then clear the finished target and approval. The line stays inactive
and the supported line retains the GitHub Latest selection.

### Validate a line snapshot

In a trusted checkout with current branch refs and tags, collect a fresh
GitHub release inventory. Include all releases by choosing a limit above
the total number of releases. Use independent Git tags for version, build and
ancestry checks.

```sh
gh release list --repo Folio-Suite/UndoKit --limit 100 \
  --json tagName,isDraft,isPrerelease,isLatest > /tmp/undokit-github-releases.json
ruby scripts/maintenance/release-lines.rb --releases /tmp/undokit-github-releases.json
```

For a transition, pass the proposed registry with `--metadata PATH` and the
previous reviewed registry with `--previous PATH`. Validate a branch cut
before accepting work that advances the new branch tip. The checker uses
`refs/remotes/origin` by default. Use `--ref-prefix refs/heads` for local
branches in a fixture checkout. For a change targeting an inactive line,
pass `--target-branch maintenance/MAJOR.MINOR` against the reviewed registry
to verify that an exceptional patch is open. The reviewer verifies that the
change falls within that approval. The validator reads the supplied inputs
and prints the supported, qualifying and development line identities as JSON.
Confirm tag signatures, live branch protection and approval authenticity
separately.

Run `ruby scripts/maintenance/release-lines_test.rb` to exercise qualification,
publication, backports and bootstrap refusals using local tags, branches and
synthetic GitHub release records.

## Choose the version and write release notes

Use a plain `MAJOR.MINOR.PATCH` annotated Git tag and matching framework marketing
version. Use a patch for compatible fixes and a minor for compatible additions.
Breaking public API or persisted-history compatibility requires a major release
from `1.0.0` onward. Keep the supported forward route from `0.2.0`, including
across major releases. A schema migration needs host authorization, a recoverable
original and a validated replacement. [History compatibility](history-compatibility.md)
defines the supported migration and recovery contract.

Advance the published framework build integer independently of the marketing
version. The annotated tags record `0.1.0` (source-only build `1`), betas
`0.2.0`, `0.2.1` and `0.2.2` (binary builds `2`, `3` and `4`), and stable
`1.0.0` (build `5`). Refresh the complete inventory before preparation and
verify it again before approval and promotion. Unpublished attempts can share a
proposed version and build, each with its own candidate identity and ZIP hash.

Draft notes for the actual change and review them against the exact candidate.
Include the version/build, supported platform and toolchain, source and binary
installation, changes and any public API migration steps. Explain storage upgrade
steps separately, including preservation of supported `0.2.0` histories, host
requirements and how to recover the pre-upgrade pair. Link the matching DocC and
the support and reporting routes. Summarize measured qualification, accepted
limits and known issues. Include source commit, the approved signer and certificate
fingerprint, ZIP and manifest SHA-256, and qualification evidence with the release.

## Prepare the fixed inputs

The [qualification policy](release-qualification.md) accepts declared-architecture
builds without dedicated Intel execution and retains floor/current OS behavioral
tests. Hardware is used for specific unresolved behaviors. Preparing a candidate
does not establish those results. If revised release documentation affects
qualification, prepare a new candidate rather than changing retained bytes.

Select an exact clean source commit containing the intended release changes.
For each version and build, verify the [full candidate dispatch](testing.md#full-candidate-check)
passed on that branch and SHA. Retain the run ID and attempt with the evidence.
Keep the same producer throughout qualification. The commands below
use `VERSION` and `BUILD` from the reviewed candidate. Refresh the inventory
before choosing them. Version 1.0.0 and build 5 below are historical.

Prepare these inputs outside the source checkout:

- The retained output directory from `scripts/assemble-xcframework.rb`, including
  `provenance.json`, all three original `.xcarchive` outputs and original dSYMs,
  and the unsigned `UndoKit.xcframework`. Keep the entire directory unchanged at its original path through preparation.
  The producer can record absolute archive paths. The verifier checks that each
  resolves inside the supplied assembly directory.
- A release documentation artifact from `scripts/documentation/site.rb` (#22):
  `manifest.json`, `producer.json`, `archive/` and `site/`. It must describe
  the selected version, same clean source commit and same Xcode build and Swift compiler, channel `release`,
  and base path `/UndoKit/versions/<version>/`. Both original DocC archive and staged
  output are retained as built. Retain the standalone clang output
  separately from the embedded clang build reported by Swift.
- A maintainer-approved publisher record. This is an explicit local input,
  supplied through the maintainer's trusted process. Keep the private key in Keychain.
- A fresh maintainer-reviewed published identity inventory. Refresh it from
  actual published releases, tags and retained release evidence immediately before
  preparation. Verify the online records again during approval and promotion.
  The tool retains and hashes the inventory.

Stage documentation with the `Versioned documentation` Actions workflow
(`documentation.yml`), operation `stage`, the selected full `source_commit`,
the candidate version and channel `release`. Download its retained output without
rebuilding it:

```sh
gh run download DOCS_STAGE_RUN_ID --repo Folio-Suite/UndoKit \
  --name undokit-docs-candidate --dir /absolute/path/to/retained/documentation-transport
mkdir /absolute/path/to/retained/documentation
tar -xf /absolute/path/to/retained/documentation-transport/undokit-docs-candidate.tar \
  -C /absolute/path/to/retained/documentation
```

Use the extracted directory as `--docs`. Confirm that `manifest.json`,
`producer.json`, `archive/`, and `site/` are at its root. Its manifest's
`producerPath` and `producerSHA256` bind the original producer record.
The `sourceCommit`, `sourceDirty: false`, full toolchain and `producerCommand`
bind the documentation build. Archive/site tree hashes bind retained output.
Keep the selected Actions run ID as staging evidence, and copy downloaded bytes
to durable retention before the Actions artifact expires. Candidate preparation
checks this initial release artifact against the binary's exact source identity.

The publisher JSON uses this schema (replace all illustrative values):

```json
{
  "schemaVersion": 1,
  "publisher": "Apple Distribution: Approved Publisher (TEAMID1234)",
  "teamIdentifier": "TEAMID1234",
  "certificateSHA256": "64 lowercase hexadecimal characters from the approved DER certificate",
  "approvedBy": "Maintainer identity",
  "approvalEvidence": "Trusted approval record reference"
}
```

The tool locates this exact public certificate in accessible keychains, verifies
its SHA-256 fingerprint, Apple Distribution common name, team and validity,
and requires its matching usable codesigning identity/private key. It does not
import certificates, export keys, configure keychains, or acquire signing access.
The assembled signature must satisfy an Apple trust anchor requirement, the
same approved leaf certificate and team, and strict signature verification.
A secure `Timestamp=` must be present in the verified signature's metadata.
Retain the raw verification output and the extracted public signing certificate.

The inventory JSON has schema version `1`, repository `Folio-Suite/UndoKit`,
`observedAtUTC` in ISO 8601 form, a nonempty `evidence` reference and a `published`
array. Each published binary identity includes three-part `version`, positive
integer-string `frameworkBuildNumber`, full lowercase `sourceCommit`, and
64-character lowercase `archiveSHA256`. For a historical source-only release, retain `installationRoute: "source-only"`,
matching `tag`/`version`, `sourceCommit` and an `evidence` reference. Set
`archiveSHA256` to `null`. Record a known published source framework build in
`frameworkBuildNumber`, using `null` only when explicitly unknown. Both binary
and known source release builds are reserved for monotonicity. For example,
`0.1.0` peels to `9e5cf63b7ba89247de8cedd9308329e74c13f82a`, and
`git show 0.1.0:Project.xcconfig` records `CURRENT_PROJECT_VERSION = 1`, so its
source-only record uses build `"1"` and archive checksum `null`. This preserves
published identities without inventing a binary release. Never use an empty inventory to bypass
known published identities. The selected version must be absent from published
identities and from local tags. Preparation never fetches, edits, or deletes tags.

## Deliberate preparation

Run the assembly command from the selected clean checkout first:

```sh
scripts/assemble-xcframework.rb --version "$VERSION" --build-number "$BUILD" --run-id UNIQUE
```

After producing and staging the matching documentation artifact, prepare from
those fixed inputs. Use a fresh output path outside the checkout and inputs:

```sh
scripts/release/candidate.rb prepare \
  --source /absolute/path/to/clean/UndoKit \
  --commit FULL_40_CHARACTER_COMMIT \
  --version "$VERSION" --build-number "$BUILD" \
  --assembly /absolute/path/to/retained/assembly \
  --docs /absolute/path/to/retained/documentation \
  --publisher-approval /absolute/path/to/approved-publisher.json \
  --published-inventory /absolute/path/to/published-identities.json \
  --output /absolute/path/to/new/candidate
```

The command checks source, archive and documentation identities, copies original
inputs, inspects platform variants/interfaces/resources and binary/dSYM UUID
pairing, and signs a separate copy of the finalized assembled XCFramework.
It verifies signing and checks that framework contents still match, creates the
single distributable ZIP once with `ditto --keepParent`, and computes its SHA-256.
It then extracts that ZIP to verify its sole root is `UndoKit.xcframework` and
that it carries those exact signed bytes, including embedded dSYMs.

No byte-identical signed rebuild promise is made. A second preparation uses a
new output directory and produces separately identified candidate evidence.
The build/archive inputs are never signed in place or removed on failure.

## Retained evidence and later verification

A successful directory includes the following files.

- `UndoKit.xcframework`, the finalized signed bundle
- `UndoKit-<version>-build<build>.xcframework.zip` and `SHA256SUMS`
- `manifest.json` and `manifest.sha256`
- `inputs/assembly/` with unchanged producer evidence, original archives and dSYMs
- `inputs/documentation/` with unchanged documentation archive, site and provenance
- the approved publisher record, published inventory, signing log and public
  signing certificate under `inputs/`.

The schema 1 manifest records version/build/source/planned tag, exact producer
configuration and procedure, measured variants/interfaces/model/privacy hashes
and binary/dSYM UUIDs, signer identity/fingerprint/secure timestamp evidence,
original producer provenance, documentation identity, ZIP checksum and a
candidate ID derived from source/version/build/ZIP/documentation identities.
Its initial `qualificationStatus` is `not-yet-qualified`.

Copy the entire candidate directory into retained storage. Verify after copying,
before qualification, and before promotion:

```sh
scripts/release/candidate.rb verify --candidate /absolute/path/to/candidate
```

Verification checks the same signed bundle bytes, approved leaf certificate and
team, and secure `Timestamp=` in the signature. Preserve the original timestamp
display in the provenance. Locale and timezone display variations are accepted.
The verifier reads the retained evidence and uses an isolated temporary directory
for extraction and certificate inspection. Bind the trusted checksum and
manifest hash values in the separate approval record.

Use the signed candidate's bundle directly for binary consumer checks:

```sh
scripts/check-binary-consumer.rb \
  --xcframework /absolute/path/to/candidate/UndoKit.xcframework
```

The consumer detects the sibling candidate `manifest.json` and invokes the full
candidate verifier before inspecting/building a consumer. Conflicting unsigned
`provenance.json` and candidate manifests are rejected. Original unsigned
assembly directories continue to use their original `provenance.json` route.
Consumer evidence records which manifest kind supplied the source and artifact
identity, its SHA-256, and the candidate ID/ZIP identity when applicable.
Require strict signature verification and a successful consumer run with the
real signed candidate.

An output path inside the source or either original input is rejected before
creating any directory or diagnostic file, including through symlink parents.
Other failed attempts retain `preparation-failure.json` and any copied artifacts,
partial signed bundle, certificate evidence and ZIP already produced. If final
verification fails, an attempted manifest is retained as `unverified-manifest.json`.
`verify` rejects a failed attempt. Use a new output directory when retrying.
Inspect and preserve original inputs and failure evidence before cleanup.

## Qualify and obtain approval

Run the [forward-port audit](maintenance/forward-port-audit.md) against the
exact candidate and refreshed maintenance histories. Retain its report with
the qualification evidence. Resolve every obligation due for this version.
Record work due on later lines separately so a pending minor fix does not
delay a qualified patch. Issue closure and milestone changes cannot clear
an obligation.

Record results against the exact source commit, `candidateID`, manifest and ZIP
SHA-256, and staged documentation hashes. Include the actual toolchain,
environment, configuration, installation route, commands and observations.
Distinguish build coverage, runtime passes, accepted scope decisions, and open
limitations using the [qualification policy](release-qualification.md). The 1.0
gate requires [history and recovery](https://github.com/Folio-Suite/UndoKit/issues/88),
[platform behavior](https://github.com/Folio-Suite/UndoKit/issues/89),
[production scale](https://github.com/Folio-Suite/UndoKit/issues/90), and
[consumer and documentation checks](https://github.com/Folio-Suite/UndoKit/issues/91).
Follow the [installed-history policy](release-qualification.md#installed-history-compatibility-evidence).
Exercise supported upgrades on copies, including the four 0.2.0 installations.
Record which existing fixtures cover the candidate or prepare a reviewed
fixture change for new behavior. Keep qualification and approval records
alongside the immutable candidate manifest.

Before seeking approval, [freeze the five release assets](documentation-site.md#freeze-the-five-release-assets)
from the verified local candidate and the sanitized qualification report.
Retain the inventory digest separately. Review the five filenames and SHA-256
digests, including the compressed DocC archive. Keep the original candidate,
the inventory and the frozen files together for recovery.

Use the [release approval CLI](maintenance/release-approval.md) to present
the candidate and obtain an explicit maintainer decision. Retain the
decision digest separately from the preparation directory. Stop if
verification fails or a mandatory result remains open. Preserve evidence and
resolve the failure before returning for approval. Any changed source, artifact
or documentation input needs a new candidate, affected checks and fresh approval.

## Publish the approved candidate

Immediately before the first publication write, refresh the source histories
and run [approval verification](maintenance/release-approval.md#verify-before-publication).
It checks the retained signed candidate, exact package, CI and inventory and reruns the
[forward-port audit](maintenance/forward-port-audit.md) against the approved
evidence. Stop if a source is missing, a late fix changes the approved
obligations or the evidence no longer matches. Repeat qualification and
obtain fresh approval for a changed candidate or obligation set.

Use the [local publication command](maintenance/publication.md) for steps
1–3. It requires immutable releases to be enabled. If a draft or tag already
exists, follow the recovery instructions there before taking any other action.
The website handoff in steps 4–5 remains separate.

1. Refresh the published identity inventory and reverify the approved candidate.
   [Check the frozen files](documentation-site.md#verify-a-retained-package)
   against the inventory digest recorded at approval.
2. Prepare the GitHub draft with the reviewed notes and exactly the five files
   in `assets/`. Compare the names and downloaded SHA-256 digests with the
   approved inventory while the release is still a draft. Stop on any mismatch.
3. Verify the signed annotated tag at the approved commit and the intended
   Latest designation before publishing the complete draft. Preserve the
   published tag and all five assets. The [1.0.0 publication](https://github.com/Folio-Suite/UndoKit/issues/93)
   is a historical example of the asset names.
4. Run [public installation verification](maintenance/public-install.md).
   Send the [documentation handoff](maintenance/website-handoff.md) with the
   published documentation and release manifest digests to the
   [Folio Suite website maintainer](https://github.com/Folio-Suite/www-folio/blob/main/docs/documentation.md).
   In `www-folio`, run **Package documentation release** with the version and
   both reviewed digests. Inspect the result with `publish=false`. With publication
   approval, use `publish=true` to retain an immutable website bundle.
5. Review the pinned bundle entry in `src/data/documentation.json` and select
   Latest explicitly. Check the numbered and Latest routes in the website build
   before the maintainer dispatches the [main-branch Pages deployment](https://github.com/Folio-Suite/www-folio/blob/main/docs/sites.md#github-pages).
   Verify `/UndoKit/versions/<version>/documentation/undokit/` and
   `/documentation/undokit/`. The old UndoKit Pages promotion path requires a
   prerelease and is retired. Uploading an asset alone leaves the live site unchanged.

## Verify the public release and handle failures

Resolve the public annotated tag to the approved commit and verify downloads
from the published release. Compare the downloaded ZIP and manifest hashes
against the approval record. Check the XCFramework signature against the
approved signer and secure timestamp, and check the documentation asset's
retained hashes against the published manifest.
Install source and downloaded binary separately from a clean consumer. Exercise
an edit and reopen and verify matching host state and History. Open the live
versioned site and check installation guidance, search, symbol links, assets
and direct refresh of a guide and a symbol deep link. Record actual results.
Use the [handoff verification and closure checklist](maintenance/website-handoff.md)
to record both outcomes. [R3](https://github.com/Folio-Suite/UndoKit/issues/94)
records the historical 1.0.0 checks. See the [first patch rehearsal](maintenance/rehearsal.md)
for remaining live checks.

If a publication step fails, stop subsequent steps and record the error, run ID
and what is already public. Keep the previous verified documentation and latest
entry in place. For an incomplete draft, verify existing assets and resume
with the same approved bytes. A website retry uses the published archive and
manifest. Never rebuild DocC or append a missing asset to a public release. Escalate
any public identity mismatch or defective release to the maintainer. With maintainer
approval, publish a withdrawal notice in the affected GitHub release notes
or a pinned advisory if the notes are locked. Identify the affected version,
impact, last safe version and paired-history recovery or upgrade procedure.
Coordinate security disclosures under [the security policy](../SECURITY.md).
Have the website maintainer restore the last verified Latest selection by
reviewing and deploying a lockfile change. Retain the shipped tag, numbered
documentation and artifact bytes as evidence. Issue a newly qualified and
approved version for the correction.

## Tooling checks and limits

Run `ruby scripts/release/candidate_test.rb`. The tests exercise the public CLI,
retained hashes, actual ZIP creation/extraction, failure preservation and refusal
paths using controlled filesystem/Git fixtures. Synthetic external `security`,
`codesign`, `plutil` and `xcrun` executables isolate signing and platform inspection.
Run `ruby scripts/documentation/release_asset_test.rb` and
`ruby scripts/documentation/tests/site_test.rb` for documentation hashing,
binding, packaging and site checks. Run `ruby scripts/release/assets_test.rb`
for the five-file package, qualification binding and offline retries. These
fixtures use synthetic signatures and qualification outcomes.

On 2026-12-11, the producer check passed on Xcode 27.2 (27B52) and Apple Swift
6.4.2. The candidate, documentation asset and site tooling suites passed 15, 2
and 16 tests respectively. Both asset tests also passed with the fixture version
set to `1.0.0`. Actual signing, exact-candidate consumer and runtime qualification,
and live verification require evidence at the release gates.
