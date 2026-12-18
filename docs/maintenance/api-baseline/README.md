<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit public API baseline

## Proposed 1.1 inventory

For #202 the proposed inventory adds `HistoryFieldBinding<Value>`,
`HistoryAttachment.bindField(_:liveUndoManager:capture:render:retireLiveEdits:)`
and `HistoryFieldBinding.performEdit(_:)` on both platforms. The new main-actor
class also adds two compiler-supplied Sendable relationships. Existing callers
can keep their native text bindings. To connect a host-owned editor, follow the
[typed field example](../../../UndoKit/UndoKit.docc/Integration/HostingYourModel.md#keep-your-own-editor-on-the-application-api)
and wrap every editor mutation in `performEdit`. The journal format stays the same.
Review the additions with the independent consumers before approving the inventory.

The [macOS](macos.tsv) and [iOS Simulator](ios-simulator.tsv) inventories add
one method per platform for #161. Use
`HistorySessionAdvanced.withSynchronousCoordinatedCopy(to:capture:)` for an
[already settled package write](../../store-lifecycle-contract.md#synchronous-package-writers).
The synchronous method requires an unused history path, including the
owner file and SQLite sidecars. The existing asynchronous method retains
its destination rules. The stored history format is unchanged.

The typed effect work in #160 added 12 declarations and two conditional
relationships per platform.
Both typed handler protocols gain preparation and recovery methods through
extensions. No new conformance requirement or outcome case is needed. Existing
handlers can keep returning `.accepted(effects)`. To check a group before saving,
use `let prepared = try prepareEffects(effects, context: context)` and return
`prepared.outcome` after the atomic commit. See the
[typed host example](../../../UndoKit/UndoKit.docc/Integration/HostingYourModel.md#check-the-actual-encoded-effects)
and [reader contract](../../history-reconstruction.md#typed-effect-readers).
The stored codec envelopes and existing history format are unchanged.

The [branch queries](../../history-retention-contract.md#reading-branches) for
#159 added 39 declarations and 27 relationships per platform to the 1.0 baseline. The Debug-only additions are unchanged. A browser can continue
using `historyPage(limit:)` for chronology or request
`try reader.branchPage(.ancestry(from: nil), limit: 20)` for the active path.
The example assumes a page size of at least 20. Existing conformers have a
default implementation that declines the new query with `.compatibility`.

## Published 1.0 baseline

The maintainer approved the public Swift API from
[PR #109](https://github.com/Folio-Suite/UndoKit/pull/109) on 2026-12-11
subject to matching consumers and symbols. Those checks passed. This is the
1.0 source API freeze for [#84](https://github.com/Folio-Suite/UndoKit/issues/84).
Publication requires explicit approval of the exact candidate at
[R1](https://github.com/Folio-Suite/UndoKit/issues/92). The freeze leaves
[supported histories from 0.2.0](../../history-compatibility.md) intact.

The 1.0 tag's macOS inventory contains 539 Swift declarations. Its
iOS Simulator inventory contains 535. Both include the
SwiftUI extensions, public signatures and access levels, availability and
extension constraints when present, and relationships such as protocol
conformances and requirements. Each line records a declaration or relationship.
The comparison omits source locations, doc comments, and symbol graph order.

The 1.0 inventories use Xcode 27.2 (27B52) and Apple Swift 6.4.2. They correspond
to the compiled Swift modules from the unsigned local archive
`0.2.2-4-558729a7ef68-evolution-272`, source commit
`558729a7ef68feec4dd0170b7ef7c75c73ef9c02`. The arm64 iOS device archive matches
the iOS Simulator inventory. The Swift compiler emits additional synthesized
declarations when importing the XCFramework's textual Swift interfaces.
Continue to use `--require-interface` for their separate import and persistence
visibility checks.

## Caller review and checks

Compared with the pre-C1 macOS graph, the inventory removes the twelve
generated Core Data aliases and adds `.noChange` to `HistoryResult` and
`HistorySubmissionResult`. See [caller migration examples](../../../UndoKit/UndoKit.docc/FirstUndoGroup.md#moving-a-beta-host-to-10)
for exhaustive switches, Foundation replacements and reader registration.
Validate focused editor commands against the manager handling the action.
The session reports combined availability, and its transaction snapshot
only describes engine eligibility. See [native routing](../../native-routing-contract.md).

A beta host that previously treated every non-acceptance as a refusal
can now distinguish a no-op. For example, when choosing a status message
after Undo or Redo, leave recovery decisions to the session owner.

```swift
import UndoKit

func statusMessage(for result: HistoryResult) -> String? {
    switch result {
    case .accepted, .noChange: return nil
    case .rejected: return "The document refused the edit."
    case .failure: return "Check the document status before retrying."
    @unknown default: return "Check the document status."
    }
}
```

Both architectures of the archived macOS and iOS Simulator frameworks
matched these declarations. The independent macOS and iOS Simulator package
and native clients passed in Debug and Release. SwiftPM Debug adds exactly
[three controlled failure methods](package-debug.tsv). The consumer runner
includes these only for that route and configuration. An injected signature
change, removal and addition failed comparison in a temporary interface.

Routine consumer checks compare the Mac host architecture and arm64
Simulator. Repeat the archive checks for both Mac and Simulator architectures
and arm64 devices at qualification to catch platform-specific differences.

The check covers the public declarations and relationships emitted by
`swift-symbolgraph-extract -skip-synthesized-members`. Review changes to
default expressions, synthesized APIs, behavior, ABI and persisted history
separately. An unchanged graph cannot establish any of those contracts.

## Verify a maintenance patch

Use a clean candidate checkout with the upstream release tags. Set
`TRUSTED` to a separate checkout or export of reviewed `main` and `BRANCH`
to the target branch, for example `maintenance/1.0`. Verify the tag and
publication using the [release procedure](../../release-preparation.md#maintain-the-release-lines).
Run from the candidate checkout.

```sh
for config in Debug Release; do
  ruby "$TRUSTED/scripts/consumer/check-patch.rb" \
    --root "$PWD" --branch "$BRANCH" \
    --lines "$TRUSTED/.github/repository/release-lines.json" \
    --configuration "$config" || exit 1
done
```

For a published line, the trusted runner reads all three inventories from
the annotated tag named by the reviewed registry. It rejects edits to the
candidate inventories, then compares the compiled package and native APIs
on Mac and iOS Simulator against temporary copies of the tagged inventories.
Only SwiftPM Debug includes the tagged failure methods. Review the platform
and symbol diff. A patch must preserve declarations and relationships,
including additions. Schedule compatible additions for a minor release.
On a qualifying line awaiting its first stable release, the runner uses the
proposed minor inventory and the review procedure below.

Keep the full package and native suites for changes to behavior, persistence
or supported upgrades. The [migration suite](../../../scripts/migration/README.md#migration-and-recovery-fixtures)
opens disposable copies of 0.2.0 fixtures, verifies refusal preserves the
original files, then exercises explicit migration and recovery. Review
documented behavior, host authorization, original retention, receipt and
Undo/Redo semantics separately. Keep private release evidence outside CI
and repeat the required platform and release qualification.

## Verify or propose an update

From the repository root, run the independent consumers in both configurations.

```sh
scripts/check-consumer.sh --route both --platform both --configuration Debug
scripts/check-consumer.sh --route both --platform both --configuration Release
```

To compare existing Release products directly, point `products` at the
`Build/Products` directory for the native build. Choose either architecture
in the universal framework.

```sh
products="${UNDOKIT_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/UndoKit}/Consumers/Build/Native/Build/Products"
ruby scripts/consumer/check-public-surface.rb macos -F "$products/Release" arm64 \
  --check-api-inventory docs/maintenance/api-baseline/macos.tsv
ruby scripts/consumer/check-public-surface.rb ios-simulator -F "$products/Release-iphonesimulator" arm64 \
  --check-api-inventory docs/maintenance/api-baseline/ios-simulator.tsv
```

For an intentional public change, request renewed maintainer review with the
symbol diff, consumer results, and a caller migration example. To prepare the
proposed diff, run the same commands with `--write-api-inventory` and temporary
output paths. Update the checked-in inventories as part of the reviewed change.
Toolchain updates can change compiler-emitted declarations and require the same
review. See the [release qualification policy](../../release-qualification.md)
for binary, runtime, and device checks.
