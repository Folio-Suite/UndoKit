<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Source and native framework platforms

The accepted resolutions of [#5](https://github.com/Folio-Suite/UndoKit/issues/5)
and [#7](https://github.com/Folio-Suite/UndoKit/issues/7) extend the independent
Swift package and native framework project to macOS 14 (arm64 and x86_64),
iOS/iPadOS 17 (device arm64), and separate simulator arm64/x86_64 products.
Both routes
carry their compiled Core Data model and privacy manifest and use Swift 6,
complete concurrency checking and the [development toolchain](../../CONTRIBUTING.md#build-and-validation).

**Toolchain amendment, 2026-12-18.** Development follows the latest production
Xcode. The original fixed producer prevented development after an Xcode update.
For each release, record the actual Xcode version and build and Apple Swift
compiler. The binary and documentation must use the same producer. Retain the
original records when verifying older releases.

The dynamic product and one-runtime-per-process rule remain: hosts and shared
domain frameworks must use the same UndoKit runtime. Independent consumers
exercise grouped Commands, Undo/Redo, durable receipts and reopen for both
integration routes. Swift Package Manager remains authoritative for unit tests.
Debug and Release checks cover different conditional-code paths.

These source/project checks do not qualify a binary release. The later
XCFramework, signing, installation and deployment-floor/current OS behavioral
gates remain required. [ADR 0008](0008-os-behavioral-qualification.md) supersedes
the original blanket Intel/physical execution requirements with architecture
build acceptance and behavior-driven hardware checks. Unsupported Apple platforms
are outside this contract.
