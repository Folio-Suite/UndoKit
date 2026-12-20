<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Testing UndoKit

Use the [development toolchain and build locations](../CONTRIBUTING.md#build-and-validation).
Run commands from the repository root.

## Choose the test target

| Boundary | Where the test belongs | What to observe |
| --- | --- | --- |
| A host using UndoKit | [UndoKitTests](../UndoKitTests/) | Receipts, delivery order, Undo and Redo, session state, retained objects and recovery |
| UndoKit opening or migrating a document | [PersistenceIntegration](../UndoKitTests/PersistenceIntegration/) in UndoKitTests | Public store outcomes, preserved host data, published fixtures and fresh-process recovery |
| A caller inside the package using UndoKitPersistence | [UndoKitPersistenceTests](../UndoKitPersistenceTests/) | Opening and copying a database, ownership, snapshots, publication and retirement |
| A field with a pending draft | [UndoKitDraftJournalsTests](../UndoKitDraftJournalsTests/) | Journal discovery, format limits and preservation of recovery evidence |
| Prepared Commands and integrity evidence | [UndoKitHistoryIntegrityTests](../UndoKitHistoryIntegrityTests/) | Published byte fixtures, transaction binding and malformed evidence |
| A working app using the framework | [Durable Notes tests](../Examples/DurableNotes/Tests/DurableNotesCoreTests/) | Document ownership, saves, sync and native editor bindings |

Each private suite links its own module. In Xcode the persistence suite needs its
own compiled model because the static library loads the model from the bundle
containing its record classes. SwiftPM supplies a resource bundle. Keep the
[released store fixtures](../scripts/migration/README.md) with the framework
tests so conversion still exercises the supported History Store entry point.

## Verify private modules

Run these checks when reviewing a target, import or membership change. The
full hosted workflow repeats them, including on candidate dispatch.

```sh
ruby scripts/modules/boundaries.rb
ruby scripts/modules/boundaries_test.rb
ruby scripts/modules/access.rb
```

The [module policy](../scripts/modules/policy.json) lists permitted direct
imports and required dependencies per target. The checker compares the SwiftPM
manifest and resolved sources with the Xcode project, linked libraries, shared
scheme, SwiftLint paths and scale inventory. It parses every conditional branch
with the selected toolchain's SwiftSyntax libraries. Add a private library and its
test target to the policy together. Only the SwiftPM tests use ScaleWorkload.

The access probe compiles persistence sources and checks both a permitted
package call and a denied internal initializer. For an integration change, also
run the [independent consumers](../CONTRIBUTING.md#build-and-validation) in both
configurations. They compare the frozen declarations, import the native textual
interface in isolation and verify the installed resources and runtime identity.
The native XCTest result check requires a passing case in every test bundle.

## Run the suites

```sh
ruby scripts/check-toolchain.rb
UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh
UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh -c release
scripts/test-package.sh --filter UndoKitPersistenceTests
```

Read the XCTest totals for **every** bundle. A filter can leave one bundle
empty. The separate Swift Testing summary can also report zero tests.

In Xcode choose the shared **UndoKit** scheme and **Product → Test** on My Mac
and an iOS simulator. To run one bundle at the command line, append
`-only-testing:UndoKitPersistenceTests` to the following command.

```sh
xcodebuild test -project UndoKit.xcodeproj -scheme UndoKit -destination 'platform=macOS'
```

Run all native XCTest bundles on the iOS runtime matched to the selected
Xcode SDK locally. Give the command a new evidence directory.

```sh
ruby scripts/test-native-ios.rb --output /tmp/undokit-native-ios-$(date +%Y%m%d-%H%M%S)
```

The runner creates a dedicated simulator while holding the shared simulator
lock and removes it after the run. The evidence directory contains the
`.xcresult`, Xcode log, XCTest summary and test tree, and a report with the
selected device, runtime build, elapsed time, and per-bundle totals. The
check requires passing cases in every bundle and in `HistoryUIKitBindingTests`.
Install the matched image in Xcode Settings if CoreSimulator cannot find it.
The separate local [consumer commands](../CONTRIBUTING.md#build-and-validation)
can fall back to another installed iOS runtime.

Exercise runtime selection, rejected results and cleanup with controlled tools.

```sh
ruby scripts/test-native-ios-fixtures.rb
```

The destinations and configurations exercise different paths.

- SwiftPM Debug enables the Swift `DEBUG` failure injection hooks. The native
  framework keeps its [reviewed API](maintenance/api-baseline/README.md) in
  both configurations. Some integration fixtures also need `@testable` access.
  For a local native Release test only, add `-configuration Release ENABLE_TESTABILITY=YES`.
- Only SwiftPM builds the bounded scale workload. Without `UNDOKIT_SCALE_SMOKE=1`
  its test explicitly skips.
- Process interruption tests require macOS. The parent checks the expected
  exit code for each crash and a fresh completion marker for every successful retry.
  Children that return normally contribute separate profiles. A deliberate process
  exit can bypass counter flushing, so use the assertions on recovered data to verify it.
  AppKit tests also require a Mac. The iOS logic tests run UIKit delegates,
  marked text and SwiftUI action routing offscreen. Run the installed examples
  separately for first-responder routing and window lifecycle.
- Full CI runs the package in both configurations, checks all native bundles on
  macOS and iOS in Debug and runs the headless Durable Notes cases. For the two window
  binding suites run the complete sample tests in an interactive Mac session.
  The installed AppKit checks send commands through the key window. Leave
  keyboard focus with the fixture while it runs.

## CI decisions

[ADR 0011](adr/0011-release-focused-ci.md) explains why review and release
require different evidence. [CI](../.github/workflows/ci.yml) runs on PRs
into `main` or `maintenance/*` and on explicit candidate dispatch. A new PR
revision supersedes its earlier run. Neither a branch push nor a merge starts
a second suite.

Run [local QA](../CONTRIBUTING.md#build-and-validation) on the proposed revision.
Record the commands, results and limits for maintainer review. Use the
[local classifier](../scripts/README.md#preview-ci-selection) to identify
documentation checks, including staging DocC and compiling executable examples.

| Change | Required hosted work |
| --- | --- |
| Recognized internal Swift sources, tests, examples and numbered maintenance records | Linux classification and final decision (`local-qa`). Run the product tests locally. |
| Recognized internal documentation, alone or alongside routine code | Also check Markdown links and notices on Linux (`local-documentation`). Validate the changed guides and archives locally. |
| External contributions, release or build inputs, CI policy and uncertain changes | Full repository and tooling checks, Debug and Release packages with scale smoke, Durable Notes, independent consumers and native Mac and iOS suites. |
| Exact release candidate, including a documentation-only change | Full suite plus DocC staging and executable guides, in one successful dispatch attempt. |

The local path requires a branch in this repository and both the PR author
and event sender to be the maintainer or Pilcrow. The workflow takes the
[classifier](../scripts/maintenance/ci-changes.rb) and
[final decision](../scripts/maintenance/ci-gate.rb) from the same reviewed
`main` revision. Classification covers the full PR diff from the merge base,
including old paths on renames. Review external revisions and workflow
changes before approving read-only runs. Keep signing and administrative
credentials out of CI.

For example, an internal edit to this page selects prose. Adding a Swift
test keeps prose on Linux and the test on the contributor's Mac. Adding
`scripts/release/prepare.rb` or changing a release procedure under
`docs/maintenance/` selects full CI even in a documentation PR. The local
preview has no PR identity and can recommend more work than the hosted run.

Full runs targeting `main` distribute the independent SwiftPM and native
framework consumers across the four existing Mac jobs. Each row runs both
routes. The simulator routes share one isolated device per configuration.

| Job | Consumer platform | Configuration |
| --- | --- | --- |
| `ios` after the native suite removes its simulator | macOS | Debug |
| `maintenance` after SwiftLint pin validation | macOS | Release |
| `package (Debug)` | iOS simulator | Debug |
| `package (Release)` | iOS simulator | Release |

Maintenance targets always require [production records](maintenance/forward-ports.md).
For local patch work, run the [patch API comparison](maintenance/api-baseline/README.md)
in both configurations with reviewed tooling from `main` and the published
line's tag. Full hosted runs keep both platforms in each package job so the
trusted runner checks the entire configuration against the same baseline.

The final **UndoKit CI** job requires successful classification for the checked
commit and exactly the expected successes and skips. An unexpected skip,
failure, cancellation or missing result blocks a passing decision. Verify
[effective branch rules](maintenance/repository-settings.md) separately
before relying on GitHub to prevent a merge. Look at the job summary for
the selection rule, results and, when the jobs API is available, elapsed time
and summed runner minutes for completed dependencies. Parallel jobs overlap.
These durations exclude the gate itself and are not billing estimates.

### Full candidate check

For every version and build, select the branch holding the reviewed candidate.
Verify protection and supply the independently recorded full SHA. A checkout
that differs from the request fails classification.

```sh
gh workflow run ci.yml --ref "$BRANCH" -f candidate="$CANDIDATE_SHA"
```

Require `classify`, `maintenance`, both `package` configurations, `ios`,
`docc`, `guides` and `UndoKit CI` to pass together. Maintenance targets
also require `records`, comparing the candidate with its first parent.
The full maintenance job includes prose validation. The standalone `prose`
job is skipped. Rerun the entire workflow if a partial retry leaves evidence
split across attempts.

[Release preparation](release-preparation.md) checks the selected branch tip
again and reconciles earlier fixes and outstanding obligations. PR checks,
local tests and a separate documentation staging run cannot replace this
dispatch. A green CI result does not authorize publication.

### Hosted acceptance

Before requiring the job, capture the run URL, checked SHA, job summary,
elapsed time and runner minutes for internal code, prose, release tooling and
a production fix. Push a second revision, verify the new result belongs to
that revision and confirm there was no push run after the update or merge.
Verify a selected job failure blocks the gate. Check the native iOS log
for per-bundle totals and UIKit coverage.

On December 16, 2026, the maintainer [closed M08](https://github.com/Folio-Suite/UndoKit/issues/145#issuecomment-7794291102)
and waived observing a live external fork PR because UndoKit has one active
developer. Keep the fork classification fixtures. External PRs still require
review and full read-only CI without signing or administrative credentials.

For the next documentation-only release candidate, record both hosted
dispatches in [#137](https://github.com/Folio-Suite/UndoKit/issues/137).
Verify that the wrong SHA fails and the exact SHA passes every required job
in one attempt. The [full candidate check](#full-candidate-check) still
applies to every release.

## Measure framework coverage

SwiftPM's default JSON can describe just the last test
bundle. Use every test executable with the merged profile. Restrict the report
to the production source directories so test fixtures and generated model
code cannot inflate the totals.

```sh
root="${UNDOKIT_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/UndoKit}"
p="$root/Package/out/Products/Debug"
UNDOKIT_SCALE_SMOKE=1 scripts/test-package.sh --enable-code-coverage

report_undokit_coverage() {
  xcrun llvm-cov report -instr-profile="$1" \
    "$p/UndoKitTests.xctest/Contents/MacOS/UndoKitTests" \
    -object "$p/UndoKitPersistenceTests.xctest/Contents/MacOS/UndoKitPersistenceTests" \
    -object "$p/UndoKitDraftJournalsTests.xctest/Contents/MacOS/UndoKitDraftJournalsTests" \
    -object "$p/UndoKitHistoryIntegrityTests.xctest/Contents/MacOS/UndoKitHistoryIntegrityTests" \
    UndoKit UndoKitPersistence UndoKitDraftJournals UndoKitHistoryIntegrity
}
report_undokit_coverage "$p/codecov/default.profdata"
```

To include the sample's app and editor paths, run the following in the same
shell against the same checkout and toolchain, before rebuilding either suite.

```sh
swift test --package-path Examples/DurableNotes --scratch-path "$root/NotesTests" --enable-code-coverage
xcrun llvm-profdata merge -sparse "$p/codecov/default.profdata" \
  "$root/NotesTests/out/Products/Debug/codecov/default.profdata" -o "$root/with-notes.profdata"
report_undokit_coverage "$root/with-notes.profdata"
```

## Investigate uncovered behavior

Use `xcrun llvm-cov show` with the same profile, executables and directories
as the report to locate uncovered lines. Use `xcrun llvm-cov export` to inspect
function counts, including protocol convenience methods and closure bodies.
A function hit establishes entry. Check the observable result separately.

- For a failed submission, check whether delivery occurred, whether the host
  retained a receipt and what happens on retry or reopen.
- For a rejected copy or migration, check both endpoints and whether the
  original can still be used. A refusal alone can hide lost evidence.
- For native editing, distinguish an editor's live Undo from a durable host
  action. Verify text, delivery count and routing after focus or ownership changes.

Keep unexecuted lines visible. Record the conditions needed to exercise them,
such as an OS write failure, concurrent file replacement or a malformed model
bundle. A line counter cannot establish that these conditions are safe.

Compare platform reports separately. Inspect the simulator run in Xcode's
Report navigator with code coverage enabled. Mac line counts omit UIKit.
Passing tests and covered lines leave separate questions for [independent
consumers](maintenance/api-baseline/README.md), [installed apps](../Examples/DurableNotes/README.md),
[production scale](production-scale.md) and [device qualification](release-qualification.md).
