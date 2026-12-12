<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Get started with UndoKit

Start with a small document and a working native editor. The
[DocC walkthrough](../UndoKit/UndoKit.docc/FirstUndoGroup.md) opens a shared
History Session, submits a typed edit, then exercises Undo, Redo and reopen.
It uses the app-owned Durable Notes types so you can run the complete host and
inspect its persisted state and outcome receipts.

## Pick your presentation

| App | Integration guide | Complete example |
| --- | --- | --- |
| AppKit | [Window and text-view wiring](../UndoKit/UndoKit.docc/Integration/AppKitIntegration.md) | [Durable Notes](../Examples/DurableNotes/README.md) |
| UIKit | [Controller and scene wiring](../UndoKit/UndoKit.docc/Integration/UIKitIntegration.md) | [iPhone/iPad](../Examples/DurableNotes/UIKit/README.md) |
| SwiftUI | [Stable owners and native-backed editors](../UndoKit/UndoKit.docc/Integration/SwiftUIIntegration.md) | [Mac](../Examples/DurableNotes/SwiftUIApp/README.md), [iPhone/iPad](../Examples/DurableNotes/SwiftUI/README.md) |

Launch the AppKit example from the repository root.

```sh
ruby scripts/check-toolchain.rb
ruby scripts/run-durable-notes.rb --launch
```

Apply its grouped example, Undo and Redo, then type in the body. Live typing uses
native Undo/Redo; **Commit typing** settles a durable Undo Group. Closing and
reopening returns to the accepted note without replaying its effects. Each
platform README includes interactive exercises and its own runner commands.

## Bring your own model

[Connect your model](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md)
explains operation declarations, typed handles, field mappings and the host lease.
Your app stores primary data and authoritative receipts atomically. UndoKit owns
the separate history database, draft journal, ordering and recovery coordination.

Keep one application-owned `HistorySessions` collection and one stable session
per working document scope. Each window or scene attaches to that session and
uses its native UndoManager route. Disconnect a disappearing presentation and
keep the session while the document is open.

When opening known history, use `.existing` so missing or corrupt history
surfaces as an issue while remaining evidence is preserved. When closing the
document, await `session.close()` and check that its phase reached `.closed`.
If it stays blocked, keep the session and report its issue. See
[recovery and storage](../UndoKit/UndoKit.docc/RecoveryAndStorage.md).

## Continue when you need more

- Choose how to integrate the dynamic package, native framework or XCFramework. [Installation routes](installation.md)
- Review responder routing, editing behavior and platform exercises. [AppKit binding contract](appkit-history-binding.md) · [UIKit binding contract](uikit-history-binding.md)
- Browse retained states, create checkpoints and clean up resources. [Reconstruction](history-reconstruction.md) · [Retention](history-retention-contract.md)
- Check persistence support and operating-system evidence. [Compatibility](history-compatibility.md) · [Qualification](release-qualification.md)

The examples include programmatic input and manual exercises. The injected
finalization failure exercise verifies recovery across a graceful reopen.
See the [qualification policy](release-qualification.md) for evidence
requirements for abrupt termination, physical file protection, hardware
keyboards and IMEs.
