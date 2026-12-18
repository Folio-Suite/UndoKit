# Installing UndoKit

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Select one dynamic runtime and resource owner per process.

## Add the source package in Xcode

For a first app, choose **File > Add Package Dependencies…**, enter
`https://github.com/Folio-Suite/UndoKit`, and add the dynamic **UndoKit** product to
your app target. For a published release, select its immutable tag. To evaluate
a source candidate, pin its exact commit. Commit the resolved package record.

Add `import UndoKit` to your Swift sources. Xcode builds the package and its
resource bundle; keep the matching compiled model and privacy resources when
embedding the app. Continue with <doc:FirstUndoGroup> to open a document session.

> Tip: To follow the guides with their app-owned `NotesDocumentLease` and
> `NoteChange` types, open the repository's Durable Notes examples. Those types
> belong to its separate `DurableNotesCore` product; adding UndoKit alone does
> not install them into your app.

## Choose one runtime for the app

> Important: The app and its domain frameworks must resolve the same UndoKit
> implementation. Linking a source build alongside a separate binary can load
> two runtimes even when their version labels agree.

@TabNavigator {
    @Tab("Swift package") {
        Resolve the repository package once and link its dynamic `UndoKit` product
        from every client. Commit resolved dependencies. Preserve the built package
        resource bundle in the installed app.
    }

    @Tab("Xcode project") {
        Link one producer framework from every client. Embed and sign that
        framework through the consuming app’s workflow.
    }

    @Tab("XCFramework") {
        Link the same complete XCFramework from all clients. Let Xcode select the
        platform and architecture slice. Verify the archive and its symbols as
        described below.
    }
}

macOS supports app embedding and deliberately host-managed shared framework
installation. The host owns the shared location, loader paths, access and signing;
UndoKit provides no system installer. iOS/iPadOS uses app embedding. One app-plus-
domain-framework process must load one UndoKit image and the matching model/privacy
resources. Verify the loaded image and bundled resources in the installed app.

## Artifacts and symbols

The complete binary contains macOS arm64/x86_64, device arm64 and separate Simulator
arm64/x86_64 variants. Each framework carries its compiled model and applicable
privacy manifest. Exact-build dSYMs belong inside the XCFramework's per-variant
debug-symbol metadata; consumers do not copy them into production app resources.
A consumer archive must preserve useful matching symbols while the exported
production app contains no dSYM bundles.

Verify the approved publisher/team and certificate fingerprint, the assembled
XCFramework's Apple Distribution signature with secure timestamp, and the final
downloaded ZIP SHA-256 against trusted release provenance. Consuming application
embedding/re-signing remains host-owned. Development or ad-hoc signatures do not
qualify a published binary's authentication.

## Current qualification boundary

The deployment floors are macOS 14 and iOS/iPadOS 17. Develop with the latest
production release of Xcode, Swift 6 language mode and complete concurrency
checking. The supported interface is Swift on these platforms. For a published
binary, check its release notes for the Xcode build and Apple Swift version used
to produce it. Other toolchains require their own qualification.

Build and simulator evidence is source/artifact-bound and does not imply
floor-OS behavior, physical hardware, binary-distribution or release acceptance.
Clean builds covering declared architectures satisfy CPU coverage without
dedicated Intel execution; actual OS behavior remains a separate requirement. A
development version label is not qualification. Use retained evidence for the exact
selected candidate or published release. Rebuild and relink clients together when
upgrading. Qualification covers the assembled runtime for the selected build.

## Topics

- <doc:FirstUndoGroup>
- <doc:RecoveryAndStorage>
- <doc:PreviewCompatibilityAndSupport>
