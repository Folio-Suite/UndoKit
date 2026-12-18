<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Prepare and resume a release candidate

Run the preparation and audit tools from a separate trusted checkout of reviewed
`main`. Independently confirm live branch protection, tag signatures and approval
authenticity. Use a complete, clean UndoKit source checkout
on the selected branch. The full commit must be at that branch's GitHub tip.
Refresh the local remote-tracking refs and published tags before starting.
Use the [release procedure](../release-preparation.md) to verify tag signatures,
stage DocC for the selected source, and obtain the approved publisher record.
Keep the staged artifact, publisher record and
[forward-port review packet](forward-port-audit.md#retain-the-reviewed-evidence)
outside the source checkout.

Preview checks the reviewed release registry on `origin/main`, unpublished
version and build, open milestone and its release blockers, relevant forward-port
obligations, full CI status and availability of the approved Keychain identity.
It validates the supplied staged DocC and any retained assembly and lists the
planned actions. Preview uses read-only GitHub requests and Keychain queries.
The proposed state directory is created only by a real preparation attempt.

```sh
scripts/release/prepare.rb preview \
  --source "$SOURCE" --branch "$BRANCH" --commit "$COMMIT" \
  --version "$VERSION" --build-number "$BUILD" \
  --publisher-approval "$PUBLISHER" --reviews "$REVIEWS" --docs "$STAGED_DOCC"
```

Check the published builds, tag commits and archive digests in `inventory`
against retained release evidence. The build must match the selected commit’s
`CURRENT_PROJECT_VERSION`. Run the same command with `prepare` and add
`--reviewed-inventory "$DIGEST" --state "$STATE"`, using the reviewed
`inventoryDigest` from preview. Only the observation time is excluded from
that digest. A change requires another review. Use a new directory under an existing parent outside the
checkout and retained inputs. Preparation requires a [candidate dispatch](../testing.md#full-candidate-check)
on the selected branch and SHA. It can reuse a complete dispatch for those
inputs. A full PR run, a historical push run or a separate DocC staging
run cannot qualify a build. If needed, preparation
dispatches the workflow after preflight and waits for the result. All required
jobs must pass in the same attempt, including DocC, guides and, on a patch
branch, production records. After a partial rerun, rerun the entire workflow.
Retain the successful run ID, attempt, branch and full commit together.
Recheck the branch tip before signing. Keep the approved identity local.

Preparation assembles the unsigned XCFramework with the selected production Xcode
under the [shared build root](../../CONTRIBUTING.md#build-and-validation).
Keep the assembly there for resume. To
use an existing assembly, include `--assembly "$ASSEMBLY"` in both commands and
retain the complete original output at its original path. The producer checks
the staged documentation, unsigned assembly and approved publisher against the
fixed inputs. The local Keychain supplies the private key for the timestamped
signature. The candidate verifier runs against the final signed bundle, ZIP,
original manifest and retained staged DocC. A successful command returns the
candidate directory, candidate ID, manifest and archive SHA-256, and CI receipt.
Use those values for [qualification and approval](../release-preparation.md#qualify-and-obtain-approval).

The state directory retains the input hashes, GitHub observations, forward-port
audit reports, CI receipt, step logs and candidate outputs. A failed command
reports its phase and records diagnostics under the same state directory.
After fixing a transient failure, resume using that directory.

```sh
scripts/release/prepare.rb resume --state "$STATE"
```

Resume refreshes release preflight and verifies the checked-out commit, recorded
input hashes and completed outputs. It reuses the unsigned assembly and
reruns verification against a completed signed candidate using its original
manifest and ZIP. A failed signing attempt remains available for inspection.
Changes to fixed inputs or completed bytes require a fresh state directory,
a new candidate and the applicable qualification checks.

Preparation refreshes the global published inventory before signing and before
returning a successful result. Unpublished attempts can share planned build
numbers. Once a release publishes a build, every later attempt must select a
higher build. An exceptional patch uses the reviewed inactive-line approval.
The supported line and GitHub Latest selection continue to follow the
[release line policy](../release-preparation.md#maintain-the-release-lines).
Treat preparation, qualification and publication as separate decisions.

Run `ruby scripts/release/prepare_test.rb` for synthetic local preparation,
resume and signing checks. The tests use the production candidate verifier with
controlled external-tool fixtures.
