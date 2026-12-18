<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit tooling

Run commands from the repository root. Start with `ruby scripts/check-toolchain.rb`.
The [contributor guide](../CONTRIBUTING.md#build-and-validation) covers the development
toolchain, shared DerivedData directory, simulator selection and cache locks.

## Choose a check

| Question | Command or procedure |
| --- | --- |
| Do the package tests pass? | `scripts/test-package.sh` and `scripts/test-package.sh -c release` |
| Do the tracked Markdown files have working local links and project notices? | `ruby scripts/maintenance/check.rb --prose` runs without Xcode. It excludes the imported Contributor Covenant from the project notice check. |
| Which test bundles run and how do I measure coverage? | [Test targets, platform differences and combined coverage](../docs/testing.md) |
| Do Debug and Release clients see the reviewed API? | [Independent package and native consumers](../docs/maintenance/api-baseline/README.md#verify-or-propose-an-update) |
| Can a host recover after process death? | On Mac run `scripts/test-package.sh --filter HistoryTransactionCrashTests` and repeat with `-c release`. The writer exits deliberately. A new process checks the same host and history. |
| Does a supported store survive migration? | [Released writer, sealed fixtures and rollback checks](migration/README.md). Use copies of historical stores. |
| Can a user run the guides? | [Compile the examples and preview DocC](../docs/documentation-site.md). The Mac walkthrough verifies receipts and reopen. |
| Do the installed examples work? | [Durable Notes](../Examples/DurableNotes/README.md) includes the AppKit, UIKit and SwiftUI runners. |
| Are links, source style, script syntax and import checksums intact? | `ruby scripts/maintenance/check.rb` |
| Does the workload fit the declared resource limits? | [Production scale procedure](../docs/production-scale.md). Start with `UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh --filter HistoryScaleTests` for the smaller fixture. |

## Preview CI selection

Run `ruby scripts/maintenance/ci-changes.rb --event pull_request --base "$BASE" --head "$HEAD_SHA"`
with the current base and PR head commit IDs in a full checkout. This plans
local QA. For a local two-commit comparison use `--event push` with the before
and after IDs. This comparison mode does not subscribe Actions to pushes.
`--release-candidate` previews the mandatory release jobs. Only a
[candidate dispatch](../docs/testing.md#full-candidate-check) can supply
release CI evidence.

Run `prose` with `ruby scripts/maintenance/check.rb --prose`. For `docc`,
build and stage the archive. For `guide-examples`, compile the examples in
Debug and Release. Follow the [documentation checks](../docs/documentation-site.md)
for both. Run the complete suite on `full`, malformed output or classifier
failure. For hosted PR selection the workflow supplies the GitHub event file
as `UNDOKIT_PR_EVENT` to the reviewed classifier from `main`. A `local-qa`
decision leaves the product checks with the contributor. A
`local-documentation` decision also runs Markdown checks on Linux.
These are the only lightweight hosted rules. The local preview can
recommend DocC or guides individually. Hosted builds of both run together
on candidate dispatch. Maintenance targets always add `records`.
See [CI decisions and candidate runs](../docs/testing.md#ci-decisions) and
[production fix records](../docs/maintenance/forward-ports.md).

## Check the tools themselves

Use the [CI workflow](../.github/workflows/ci.yml) for the maintained checks.
The following groups exercise the runners with fixtures. Run the Ruby files
with `ruby scripts/<path>`.

| Area | Checks |
| --- | --- |
| Production Xcode selection and compiler identity | `toolchain_test.rb` |
| Maintenance diagnostics and symbol comparisons | `maintenance/check-fixtures.rb`, `consumer/public-api-inventory-test.rb` |
| Issue templates, labels and release planning | `maintenance/intake_test.rb` |
| [Maintenance branch bootstrap](../docs/maintenance/bootstrap.md) | `maintenance/bootstrap_test.rb` |
| [Candidate qualification](../docs/maintenance/qualification.md) | `release/qualification_test.rb`, `release/qualification-runners_test.rb` |
| [Repository settings](../docs/maintenance/repository-settings.md) | `repository/settings_test.rb` |
| [Candidate preparation](../docs/maintenance/candidate-preparation.md) | `release/preflight_test.rb`, `release/prepare_test.rb` |
| [Freeze and verify the five draft assets](../docs/documentation-site.md#freeze-the-five-release-assets) | `release/assets_test.rb` |
| [Exact release approval and public audit entry](../docs/maintenance/release-approval.md) | `release/approval_test.rb` |
| [Publish and recover an approved release](../docs/maintenance/publication.md) | `release/publish_test.rb` |
| [Public installation](../docs/maintenance/public-install.md) and [website handoff](../docs/maintenance/website-handoff.md) | `release/public-install_test.rb`, `release/website-handoff_test.rb` |
| [Simulated maintenance cycle and readiness](../docs/maintenance/rehearsal.md) | `release/publish_test.rb -n /test_rehearsal/`, `repository/settings_test.rb` |
| Release line transitions and CI selection | `maintenance/release-lines_test.rb`, `maintenance/ci-changes-fixtures.rb` |
| CI workflow and final decision | `maintenance/ci-workflow_test.rb`, `maintenance/ci-gate_test.rb` |
| Production fixes and published API | `maintenance/forward-ports_test.rb`, `consumer/check-patch-test.rb` |
| [Candidate forward-port audit](../docs/maintenance/forward-port-audit.md) | `release/forward-port-audit_test.rb` |
| Native iOS test evidence, simulator cleanup and consumer recovery | `test-native-ios-fixtures.rb`, `test-native-consumer.rb` |
| Native and scale runners | `test-uikit-runner.rb`, `test-scale-simulator.rb`, `test-scale-runner.rb` |
| DocC staging and release assets | `documentation/tests/site_test.rb`, `documentation/release_asset_test.rb` |
| Assembly and release verification | `xcframework/contract_test.rb`, `release/candidate_test.rb` |

The Mac scale runner tests build the probe and exercise resource refusal.
Follow the [scale safeguards](../docs/production-scale.md#declared-guards-and-measurement-ownership)
before running them. Simulator fixtures and synthetic signatures cannot
establish physical behavior or publisher trust.

## Preserve the evidence

For an actual distribution, use the [release runbook](../docs/release-preparation.md)
in order. The [assembly tool](assemble-xcframework.rb) produces an unsigned
framework and a provenance record. Keep the original paths and archives.
The [binary consumer](check-binary-consumer.rb) exercises installations.
The [candidate tool](release/candidate.rb) prepares and verifies a separate
signed copy. Its input hashes bind it to a particular source revision and
[DocC artifact](../docs/documentation-site.md#stage-a-release).

Record the source, configuration, toolchain and actual environment alongside
each result. Copy reports needed for review out of disposable build caches.
Keep private host data, credentials and signing keys outside the repository.
