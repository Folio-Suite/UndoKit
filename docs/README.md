<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit 1.0 guides

## Integrate UndoKit

Start by [running Durable Notes](getting-started.md) or
[installing UndoKit](installation.md) in an existing app. Use the
[DocC walkthrough](../UndoKit/UndoKit.docc/FirstUndoGroup.md) to follow one
edit through acceptance, Undo, Redo and reopen.

| Task | Guide |
| --- | --- |
| Keep multiple windows on one document | [Session ownership](session-interface-design.md) |
| Register handlers and retain readers for older edits | [Typed operations](typed-interface-contract.md) |
| Route Undo to a focused editor | [AppKit](appkit-history-binding.md) · [UIKit](uikit-history-binding.md) · [SwiftUI on Mac](swiftui-appkit-history-binding.md) |
| Resolve an interrupted edit | [Recovery and storage](../UndoKit/UndoKit.docc/RecoveryAndStorage.md) |
| Rebuild a past state without moving the live Undo position | [Reconstruction](history-reconstruction.md) |
| Keep checkpoints and release unused resources | [Retention](../UndoKit/UndoKit.docc/RetainedHistoryAndResources.md) |
| Upgrade a beta app | [Caller changes](../UndoKit/UndoKit.docc/FirstUndoGroup.md#moving-a-beta-host-to-10) · [History migration and rollback](history-compatibility.md) |

Use the [support policy](support.md) for supported versions and
[security policy](../SECURITY.md) for private reporting.

## Work on the framework

Read the [domain glossary](../CONTEXT.md) and [contributor guide](../CONTRIBUTING.md)
before changing an interface. The [API baseline](maintenance/api-baseline/README.md)
records the reviewed surface. The [test guide](testing.md) explains target ownership
and coverage. The [tooling guide](../scripts/README.md) maps changes
to checks.

| Responsibility | Contract and implementation | Decision |
| --- | --- | --- |
| Prepare, deliver and reconcile a Command | [Durable acceptance](durable-acceptance-contract.md) · [Transactions](../UndoKit/Modules/Transactions/) | [Scope ownership](adr/0001-transaction-module-ownership.md) |
| Protect a Recovery Plan against pruning | [Retention contract](history-retention-contract.md) · [Consolidation](retention-implementation.md) | [Retained history](adr/0002-retained-history-module-ownership.md) |
| Encode edits and verify receipts | [Host integration](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md) · [Adapters](../UndoKit/Modules/HostAdaptation/) | [Host isolation](adr/0003-host-adaptation-module-ownership.md) |
| Keep one runtime across the app and its frameworks | [Swift package](../Package.swift) · [Binary distribution](binary-distribution.md) | [Package](adr/0004-independent-source-package.md) · [Platforms](adr/0005-preview-source-and-project-platforms.md) |
| Settle drafts and choose a manager | [Editing](native-editing-session-contract.md) · [Routing](native-routing-contract.md) | [Live Undo](adr/0006-uikit-live-and-durable-undo.md) · [Shared coordination](adr/0007-shared-native-history-coordination.md) |
| Open, copy and migrate history | [Store lifecycle](store-lifecycle-contract.md) · [Persistence implementation](../UndoKitPersistence/) | [Private Core Data model](adr/0009-private-persistence.md) |
| Decide when to add a private compiler target | [Public interface checks](maintenance/api-baseline/README.md) | [Module ownership](adr/0010-private-module-ownership.md) |
| Choose local and hosted checks | [PR and candidate checks](testing.md#ci-decisions) · [Workflow](../.github/workflows/ci.yml) | [Release-focused CI](adr/0011-release-focused-ci.md) |
| Credit AI agents as co-authors | [AI-assisted development](../CONTRIBUTING.md#ai-assisted-development) | [Agent co-authorship](adr/0012-agent-co-authorship.md) |

## Qualify a release

1. Follow [release preparation](release-preparation.md) to verify the
   [candidate dispatch](testing.md#full-candidate-check) for the exact commit,
   check the [signing identity](signing-identity.md), assemble the framework and
   [stage matching DocC](documentation-site.md).
2. Apply the [qualification policy](release-qualification.md). Separate
   [architecture and runtime evidence](adr/0008-os-behavioral-qualification.md).
   Check [historical stores](../scripts/migration/README.md), recovery,
   [production scale](production-scale.md) and installed consumers.
3. Record approval of the exact candidate before
   [publication and verification](release-preparation.md#publish-the-approved-candidate).
