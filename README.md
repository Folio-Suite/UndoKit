<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit

UndoKit gives Swift apps persistent Undo and Redo on Mac, iPhone and iPad.
A user can undo individual keystrokes in an active editor, commit an edit,
then close and reopen the document and undo the entire edit.
Your app keeps its data model and decides what each edit means.

Start with [UndoKit 1.1.0](https://github.com/Folio-Suite/UndoKit/releases/tag/1.1.0)
and its [versioned guides](https://github.com/Folio-Suite/UndoKit/tree/1.1.0/UndoKit/UndoKit.docc).
See the [support policy](docs/support.md) for maintenance coverage and
[Latest](https://foliosuite.dev/documentation/undokit/) for current guides.

## Choose who coordinates editing

**Start with the application API** (shared sessions) when you want UndoKit to coordinate a document across
windows. Keep one `HistorySessions` collection in the app and open a shared
`HistorySession` for the document. A button can send a typed rename immediately.
A bound editor can keep a draft while the user types. The session makes a second
window's Undo wait for that draft to settle. For browsing, checkpoints or a
coordinated Save, use `session.advanced` on that same session.

**Choose the transaction API** when your app already coordinates its editors,
drafts and window lifetimes. Open a `HistoryEngine` directly or through a
`HistoryStore`. Submit complete Commands through `HistoryTransactions`. UndoKit
orders and records them, manages durable Undo and Redo and coordinates recovery.
Your app must prevent document operations from bypassing an unfinished edit.

A [host-owned editor](UndoKit/UndoKit.docc/Integration/HostingYourModel.md#keep-your-own-editor-on-the-application-api)
can bind a paragraph through `HistoryAttachment.bindField`. The app keeps its text
view and live Undo actions. The session protects the unfinished edit when another
window acts. If you submit only finished Commands, protect drafts in the app.

Use one owner for each history scope. Either way, your app validates edits
and saves the model change together with a receipt recording its outcome.

## Try it in a small app

[Durable Notes](Examples/DurableNotes/README.md) is a small persisted note editor
with AppKit, UIKit and SwiftUI hosts. From this checkout, launch the Mac app:

```sh
ruby scripts/check-toolchain.rb
ruby scripts/run-durable-notes.rb --launch
```

Choose **Apply grouped example**, Undo, then Redo. Type into the body and try native
Undo/Redo before **Commit typing**. Close and reopen to see the committed note and
history return. The example keeps its Note and authoritative receipts separately
from UndoKit's history database.

| Build with | Guide | Runnable app |
| --- | --- | --- |
| AppKit | [Window and text-view integration](UndoKit/UndoKit.docc/Integration/AppKitIntegration.md) | [Durable Notes](Examples/DurableNotes/README.md) |
| UIKit | [View-controller and scene integration](UndoKit/UndoKit.docc/Integration/UIKitIntegration.md) | [iPhone/iPad app](Examples/DurableNotes/UIKit/README.md) |
| SwiftUI | [Native-backed editors and stable owners](UndoKit/UndoKit.docc/Integration/SwiftUIIntegration.md) | [Mac](Examples/DurableNotes/SwiftUIApp/README.md) · [iPhone/iPad](Examples/DurableNotes/SwiftUI/README.md) |

Already own a rich-text view? [Paragraph Editor](Examples/ParagraphEditor/README.md)
shows two AppKit windows using the application API. Try formatting a word in one
window and requesting document Undo from the other.

## Integrate your own document

1. [Add the dynamic UndoKit product](docs/installation.md) to your app. The source
   package is the simplest starting route. Native-project and XCFramework routes
   are also supported.
2. [Open one shared session and submit a typed edit](UndoKit/UndoKit.docc/FirstUndoGroup.md).
   Keep `HistorySessions` in your app owner. Share a `HistorySession` across windows
   displaying the same document. Give each presentation its own attachment.
3. Bind your native editor and supply the attachment's UndoManager through the
   platform's normal responder route. In SwiftUI, retain the native editor/binding
   outside transient view values and present it with `NativeHistorySwiftUIEditor`.
4. [Connect your model and receipts](UndoKit/UndoKit.docc/Integration/HostingYourModel.md).
   Declare each operation once and submit typed values at the call site. Your host commits
   complete group effects and authoritative receipts atomically in its own store.
5. [Localize group names](Examples/DurableNotes/README.md#naming-accepted-groups)
   in the host. Keep stable keys in history and resolve them in the user's language.
6. Follow the [recovery guide](UndoKit/UndoKit.docc/RecoveryAndStorage.md)
   to reconcile interrupted transactions against authoritative receipts before retrying.

UndoKit handles ordering, history persistence, native draft settlement and recovery.
Your app retains its model and validates what an edit means. Closing a window
requires detaching that window. Close the shared session when the document closes.

Upgrading from a beta? Review the [caller changes](UndoKit/UndoKit.docc/FirstUndoGroup.md#moving-a-beta-host-to-10)
and [history compatibility policy](docs/history-compatibility.md) before opening
existing documents. Keep readers for operations already stored in history.

## Ownership

| UndoKit owns | The host owns |
| --- | --- |
| Command ordering, durable preparation/finalization and recovery evidence | Domain meaning, validation, no-op filtering and authoritative atomic effects |
| Undo Group relationships, retained History and bounded reconstruction material | Durable outcome receipts, codecs and required host resources |
| Native binding admission, draft journaling and editing settlement | Stable document/session ownership, presentation and retention policy |

UndoKit is **not a primary datastore or backup system**. It does not infer success
from a request, choose how to compensate domain effects, or recover deleted host
content from opaque payloads without the host's codecs and resources.

## Platform and tooling contract

| Target | Declared floor | Architectures |
| --- | --- | --- |
| macOS | 14 | arm64, x86_64 |
| iOS/iPadOS device | 17 | arm64 |
| iOS/iPadOS Simulator | 17 | arm64, x86_64; separate device variant |

Develop with the **latest production Xcode** and its Apple Swift compiler in Swift 6 mode
with complete concurrency checking. The table lists build targets. Check
the selected release’s evidence for tested environments. Direct Objective-C
use and other Apple platforms are outside the supported matrix.

Use one UndoKit runtime per process. When upgrading, rebuild the app and its
frameworks against the same version. See [binary integration](docs/binary-distribution.md)
for resources, signing and matching dSYMs.

## Build and verify

```sh
ruby scripts/check-toolchain.rb
scripts/test-package.sh
scripts/test-package.sh -c release
scripts/check-consumer.sh --route both --platform both --configuration Debug
scripts/check-consumer.sh --route both --platform both --configuration Release
```

Use Xcode's configured default DerivedData. Repository runners reuse locked build
databases under `~/Library/Developer/Xcode/DerivedData/UndoKit`; see
[contributor prerequisites and scoped checks](CONTRIBUTING.md). Build settings and
universal compilation do not establish OS behavioral passes. The
[qualification policy](docs/release-qualification.md) accepts declared-architecture
builds without dedicated Intel execution while retaining floor/current OS tests
and physical checks for specific unresolved behaviors. The
[guarded production scale protocol](docs/production-scale.md) is opt-in; its
reports distinguish full workloads, simulator smoke and physical measurements.

## Compatibility, support and provenance

There is no promised migration from `0.1.0` or experimental stores. Unsupported
stores are preserved and refused. The published `0.2.0` baseline establishes the
supported persisted-history contract. UndoKit 1.0 upgrades that
format explicitly, validates the replacement and automatically archives the old
history. See the [migration and recovery instructions](docs/history-compatibility.md#migration-and-continuity-promises)
and [when to delete the retired archive](docs/history-compatibility.md#when-to-delete-a-retired-archive).

Use [GitHub Issues](https://github.com/Folio-Suite/UndoKit/issues) with a small
sanitized reproduction and version/source, route, architecture, OS and tooling.
Never post real host databases, user content or raw payloads. Follow
[SECURITY.md](SECURITY.md) for private vulnerability reporting. See the
[support policy](docs/support.md) for maintenance scope and upgrade guidance.

## Find your way around

- **App developers** can follow the [integration guides](docs/README.md#integrate-undokit)
  and the [DocC catalog](UndoKit/UndoKit.docc/UndoKit.md).
- **Contributors** can start with the [domain glossary](CONTEXT.md),
  [implementation guide](docs/README.md#work-on-the-framework) and [contribution guide](CONTRIBUTING.md).
- **Release maintainers** can follow the [qualification and distribution steps](docs/README.md#qualify-a-release).

UndoKit originated in Folio and is maintained independently under the
[MIT license](LICENSE). See [source provenance](UPSTREAM.md).
