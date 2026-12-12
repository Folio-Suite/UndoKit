<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit tooling

Run commands from the repository root. Start with `ruby scripts/check-toolchain.rb`.
The [contributor guide](../CONTRIBUTING.md#build-and-validation) covers the pinned
toolchain, shared DerivedData directory, simulator selection and cache locks.

## Choose a check

| Question | Command or procedure |
| --- | --- |
| Do the package tests pass? | `scripts/test-package.sh` and `scripts/test-package.sh -c release` |
| Which test bundles run and how do I measure coverage? | [Test targets, platform differences and combined coverage](../docs/testing.md) |
| Do Debug and Release clients see the reviewed API? | [Independent package and native consumers](../docs/maintenance/api-baseline/README.md#verify-or-propose-an-update) |
| Can a host recover after process death? | On Mac run `scripts/test-package.sh --filter HistoryTransactionCrashTests` and repeat with `-c release`. The writer exits deliberately. A new process checks the same host and history. |
| Does a supported store survive migration? | [Released writer, sealed fixtures and rollback checks](migration/README.md). Use copies of historical stores. |
| Can a user run the guides? | [Compile the examples and preview DocC](../docs/documentation-site.md). The Mac walkthrough verifies receipts and reopen. |
| Do the installed examples work? | [Durable Notes](../Examples/DurableNotes/README.md) includes the AppKit, UIKit and SwiftUI runners. |
| Are links, source style, script syntax and import checksums intact? | `ruby scripts/maintenance/check.rb` |
| Does the workload fit the declared resource limits? | [Production scale procedure](../docs/production-scale.md). Start with `UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh --filter HistoryScaleTests` for the smaller fixture. |

## Check the tools themselves

Use the [CI workflow](../.github/workflows/ci.yml) for the maintained checks.
The following groups exercise the runners with fixtures. Run the Ruby files
with `ruby scripts/<path>`.

| Area | Checks |
| --- | --- |
| Maintenance diagnostics and symbol comparisons | `maintenance/check-fixtures.rb`, `consumer/public-api-inventory-test.rb` |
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
