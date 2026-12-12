<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit 1.0 repository cleanup

[Issue 82](https://github.com/Folio-Suite/UndoKit/issues/82) follows the
[merged corrections](https://github.com/Folio-Suite/UndoKit/pull/109).
The inventory starts at `0d24ba5` on 2026-12-11. Counts describe that revision.

## Inventory and decisions

| Area | Findings |
| --- | --- |
| Code | Of 218 Swift files, 82 belong to UndoKit, seven to UndoKitPersistence, 57 to tests, 25 to examples, 13 to tools, 33 to prototypes and one to the package manifest. The framework imports Apple modules and its internal persistence target. No duplicate Swift imports were found. |
| Dependencies | SwiftPM exports one dynamic library with no external package dependencies. The native project pins SwiftLintPlugins 0.65.1 for development. The [maintenance gate](../../scripts/maintenance/check.rb) checks the pin and lint configuration. |
| Resources and privacy | Both model versions and the selector remain in [persistence resources](../../UndoKitPersistence/Resources/). The privacy manifest declares no tracking or collected data. File metadata checks in StoreFiles and StoreMigration use the declared timestamp category. Copy preflight checks available disk space. The manifest retains C617.1, 3B52.1 and E174.1. |
| Prototypes and histories | Keep the five prototype packages as historical evidence. The [compatibility record](../history-compatibility.md) uses the storage comparison. The [migration tools](../../scripts/migration/README.md) still need the released writer and all nine 0.2.0 profiles. Its old bundle name belongs to the tagged build. |
| Documentation and attribution | Checked local destinations across the Markdown inventory and corrected the scale instructions. Keep the three original research documents with their [import history](../../UPSTREAM.md), Contributor Covenant attribution and [agent template license](../agents/MATT-POCOCK-LICENSE). The preserved Git bundle verified and the three preservation checksums matched. |
| Automation | Two GitHub workflows cover CI and versioned documentation. Maintained scripts include 32 Ruby files, two shell entry points and two Python migration tools. The scale runners now share source discovery and a separate test assertion checks their reports. |

## Findings and verification

The Mac and iOS reports both missed the new persistence target. Regression
tests reproduced the missing hashes. The Mac runner also picked up an older
bundle, XCTest copies and an unrelated dynamic library from a reused cache,
while missing the optimized model and version metadata. A clean ScaleProbe
build and its load commands confirmed that it links the package targets
directly. See the [current scale protocol](../production-scale.md).

One redundant retention branch in the Debug save-failure hook accounted for
the last SwiftLint exemption. Removing it preserved the failure and rollback
tests. The reviewed baseline is empty. The [generated Core Data import
warning](../research/2026-10-15-coredata-public-import-warning.md) remains
visible. No diagnostic suppression was added.

Local validation used Xcode 27.2 (27B52) and Apple Swift 6.4.2.

- Clean package tests passed in Debug (209) and Release (191), including
  migration and the only explicitly skipped-by-default case. CI now opts into
  that bounded 100-group test. Debug failure injection remains conditional.
- Clean Durable Notes suites passed in Debug (25) and Release (24).
- Independent SwiftPM and native consumers passed in Debug and Release on
  macOS and iOS 27.2 Simulator. All nine DocC examples passed both configurations.
  Each package configuration also passed all nine released-writer migration tests.
- The Mac runner passed three tests with both empty and reused build caches.
  Four controlled simulator tests passed. A Release simulator build produced
  matching embedded and external source hashes for 112 inputs, including all
  11 persistence files.
- Seven maintenance fixtures and 49 UIKit runner, documentation, release and
  XCFramework tooling tests passed. Both workflow files parsed. All 16 Python
  files parsed, including the historical prototype scripts.

These checks ran locally. The CI workflow change awaits a hosted run.
This pass did not run production scale workloads, requalify original sealed
exports, exercise physical devices or publish a candidate. Local link checks
do not validate external sites.
