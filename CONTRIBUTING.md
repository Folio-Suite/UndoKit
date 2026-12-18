<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Working on UndoKit

UndoKit is a standalone Swift Package. Swift Package Manager is the authoritative
source build and test workflow; the Xcode project is an optional developer
harness.

## Community participation

Use [GitHub Issues](https://github.com/Folio-Suite/UndoKit/issues) for bug
reports and feature proposals. Discuss substantial behavior or architecture
changes before implementation. Use fictional examples and remove private
or sensitive data from screenshots and logs.

You can file a report without choosing a priority or release. Maintainers
use the [triage and scheduling guide](docs/agents/triage-labels.md) to
classify the work and assign a milestone once a release is planned.

Report suspected security vulnerabilities privately through the process in
[SECURITY.md](SECURITY.md). Follow the [Code of Conduct](CODE_OF_CONDUCT.md)
in all project spaces.

For pull requests, explain the user need, summarize the change, link related
issues, and record local QA on the proposed revision with commands, results
and any remaining validation limits. The maintainer reviews this evidence
before merging. Routine internal changes rely on local product tests. See
[CI decisions](docs/testing.md#ci-decisions) for hosted requirements.
For a production fix, link its [maintenance record](docs/maintenance/forward-ports.md)
and identify the regression each affected release must cover.
Both `main` and `maintenance/*` require an up-to-date PR, resolved discussions
and GitHub Actions' `UndoKit CI` result. All external fork contributors need
approval before their workflows run. Review the [maintenance rehearsal](docs/maintenance/rehearsal.md)
before the first patch. A milestone records a plan and grants no release authority.

## AI-assisted development

Engineering workflows are contributor-managed tools. A clone does not install
global skills or pin their versions. Contributors remain responsible for
reviewing, validating, and licensing AI-assisted work.

Repository integration lives in [AGENTS.md](AGENTS.md) and its linked
`docs/agents/` configuration. These files configure issue tracking, triage,
and domain-document consumption for skills such as triage, to-tickets,
to-spec, wayfinder, and domain-modeling when installed.

The configuration adapts [Matt Pocock's skills](https://github.com/mattpocock/skills).
Preserve his attribution and the [retained MIT notice](docs/agents/MATT-POCOCK-LICENSE)
when changing imported template material.

## Build and validation

Develop with the **latest production release of Xcode** and its bundled Apple
Swift compiler. Keep Swift 6 language mode and complete concurrency checking.
Install production updates as they ship. Betas and release candidates are for
experiments.

Run `ruby scripts/check-toolchain.rb`. It prints the selected Xcode build and
compiler and flags an older selection when a newer production Xcode is installed
under `/Applications`. Select the intended app with `DEVELOPER_DIR`. Hosted Mac
jobs select the newest installed production version for that job. These checks
use local bundle metadata and exclude labeled previews. They cannot tell whether
Apple has shipped a newer version or identify a preview renamed as a final build.
Keep the Mac and runner image current.

[Release records](docs/release-preparation.md) identify the actual Xcode version,
build and Swift compiler for each candidate. A previous release's tools do not
constrain new development.

Run `scripts/test-package.sh` and `scripts/test-package.sh -c release`.
See the [test guide](docs/testing.md) for target selection, platform differences
and coverage across all test bundles.

Source/project targets explicitly use macOS 14 and
iOS/iPadOS 17 floors; macOS and simulator products cover arm64/x86_64, and
device products arm64. These settings are declarations, not hardware qualification.

For integration changes, run `scripts/check-consumer.sh --route both --platform
both --configuration Debug`, then the same command with `Release`. This checks
independent package/native consumers, grouped transactions, host receipts,
Undo/Redo and reopen on macOS and an installed iOS simulator app. The native
macOS framework must contain both architectures and the installed consumers
must carry the compiled model and privacy manifest. Build output belongs under
`~/Library/Developer/Xcode/DerivedData/UndoKit`, shared across checkouts.
Set `UNDOKIT_DERIVED_DATA` to override this root (for example on CI).
The package runner reuses a locked `Package` scratch directory; concurrent
package runs wait for its owner rather than sharing mutable build state.
Consumer runs reuse locked build databases under `Consumers/Build` and remove
temporary stores/projects on completion; `--keep` retains stores, generated
projects and reports, without duplicating the shared build caches. Build-product
paths in reports describe that run and may be overwritten by the next run.
Use Xcode's default Derived Data location in workspace settings. Avoid
checkout-local build caches and retain large consumer artifacts only when needed.
Simulator checks use CoreSimulator’s runtime match for the selected Xcode and
an available device from that runtime. If the matched image is missing, the
runner uses an installed iOS runtime from CoreSimulator’s inventory. Each launch uses isolated stores and
reports. The package and native consumer check creates and removes a temporary
device. It retries installation once only if CoreSimulator reports error 405
for a shutdown and the same device is still shut down. Other runners restore
devices they boot to shutdown afterward.
Full hosted CI runs both package configurations with the bounded 100-group
scale test enabled. For local package QA, set `UNDOKIT_SCALE_SMOKE=1` on
both commands to include that test. A routine internal PR can pass its
hosted checks without compiling Swift. Refresh local evidence after each
revision and explain any skipped coverage in the PR.
The [production workloads](docs/production-scale.md) still run separately.
Debug-only injected failure cases do not exist
in Release; all ordinary durability and consumer cases run in both. Clean builds
covering declared architectures satisfy CPU coverage without dedicated Intel
execution. Floor/current OS behavior, specific unresolved physical-device
questions and binary distribution acceptance remain separate release gates;
see [the qualification policy](docs/release-qualification.md).

Scale other checks to the change. For documentation and templates, check local
links, copyright and license notices with `ruby scripts/maintenance/check.rb --prose`.
Use the [local preview](scripts/README.md#preview-ci-selection) to plan
DocC and executable guide checks. For maintenance fixes, also run the
[patch consumer comparison](docs/maintenance/api-baseline/README.md)
from reviewed `main` in Debug and Release.
Persistence and recovery changes require meaningful preservation and failure
recovery checks; report limitations in runtime or consumer validation explicitly.

For DocC integration examples, run `ruby scripts/check-documentation-examples.rb
--configuration Debug` and repeat with `Release`. The checker compiles the actual
Markdown snippets for Mac and iOS Simulator; on Mac it also verifies the persisted
rename/Undo/Redo/reopen walkthrough. See [documentation upkeep and local
preview](docs/documentation-site.md) for DocC builds and evidence limits.

## Versioning and dependencies

Consumers in development may track compatible releases within a major version.
Beta consumers stay within a minor version. Pin an exact version for release
engineering and commit the resolved dependencies at every stage. See the
[support policy](docs/support.md) for source and history compatibility.

Read the [reviewed release lines](.github/repository/release-lines.json) on
`main` before preparing a fix. Target the supported maintenance branch for
routine production fixes and `main` for new development. If the same bug
affects newer releases, track the fix and regression evidence for each
affected target version, including any version in final qualification. Work
already due in a version keeps that deadline when the version moves from
`main` to its qualification branch. Get maintainer approval before targeting
an inactive branch. The [release guide](docs/release-preparation.md#maintain-the-release-lines)
describes branch cuts, support handoff and exceptional backports.

Before changing a public declaration, read the [API review procedure](docs/maintenance/api-baseline/README.md).
The public API check compares Swift declarations and relationships. Review behavior,
documentation, default values and compatibility with existing histories separately.

## Documentation changes

Write a DocC summary for each public declaration. Explain what callers need to
know before invoking an operation and what can still happen if it fails. Cover
ownership, isolation, cancellation, retry identity, side effects and resource
lifetimes where applicable. Put shared contracts on protocol requirements.
Describe any extra restrictions where the implementation introduces them.

Use implementation comments to explain decisions that are easy to reverse by
mistake. For example, the two saves before host delivery tell a later process
whether it can cancel preparation or must ask the host for an outcome. Link
to the [domain glossary](CONTEXT.md) and [guides](docs/README.md) for vocabulary
and longer explanations. Follow the [DocC checks](docs/documentation-site.md)
for both platforms.

## Licensing

UndoKit retains the MIT license and `the Folio Project` copyright holder from
its Folio source. Preserve original notices and creation years when importing
files. Use the appropriate creation year for new project-authored files:

- `SPDX-FileCopyrightText: 2026 the Folio Project`
- `SPDX-License-Identifier: MIT`

Use the file format's comment syntax. Keep shebangs, XML declarations, Xcode
encoding markers, and Markdown front matter in their required positions.
Project-owned formats without comments, such as JSON, are covered by the
repository's [MIT license](LICENSE); do not create license sidecars.

Xcode FILEHEADER templates configure notices for new source files; preserve
the framework's shared IDETemplateMacros.plist when migrating its project.
These templates do not rewrite existing notices or update years on each build.

Environment-generated files do not require copyright or SPDX notices or license
sidecars. This includes Xcode-generated or maintained Core Data model XML,
storyboards, project files, shared schemes, and generated source. Accept the
development environment's serialization changes without restoring notices it
removes. This exemption does not remove attribution or license obligations for
imported third-party material.

Preserve upstream authorship and license terms for imported skills and the
Contributor Covenant in CODE_OF_CONDUCT.md.
