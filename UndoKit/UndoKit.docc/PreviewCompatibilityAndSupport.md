# Beta compatibility and support

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Distinguish intended support, actual qualification and published identity.

## Beta promises

The published beta baseline is version 0.2.0, followed by published 0.2.1.
Their compatibility promises begin with their actual qualification, not a planned
version label or development build. Version 0.2.2 is a maintenance candidate
adding the native-name resolver while preserving existing source compatibility.
Its release qualification remains pending. No migration from tagged 0.1.0 or experimental stores
is promised. Unsupported history is preserved and refused.

After the qualified beta, patches preserve public source compatibility and
documented behavior; minor 0.x releases may change APIs with migration guidance.
Supported retained histories remain usable directly or through supported
structural migration, subject to the host's retained codecs/resources. From 1.0,
public API or persisted-compatibility breaks require a major release, with a
supported forward migration or documented staged upgrade for supported stores.
There is no downgrade guarantee or promise that older readers open newer stores.

In this development version, opening a 0.2.0 history reports
`migrationRequired`. Close writers, coordinate the history and its host document,
then call `HistoryStore.migrate(from:to:workingIdentity:)` with a new destination.
UndoKit validates and publishes the replacement, then retires the original
SQLite family to the source filename with `.retired` appended. Retry with the
same paths after interruption. Open the destination with the document's existing
receipts before accepting edits. The host retains its document format, codecs
and resources.

### Cleaning up after migration

Keep the entire `.retired` folder through any migration retry. It can restore
the pre-upgrade history when paired with the host document and resources from
the same point in time. It contains no later edits.

Once migration succeeds, the document reopens with its receipts, and the app
has saved the new history location, the host can delete that specific folder
when it no longer needs the rollback point. Use the document's normal file
coordination. Deleting an archive in iCloud Drive also removes it on other
synced devices. Future launches should open the new history directly.

## Release identity and evidence

A published release uses an immutable plain three-part annotated tag, matching
marketing version, monotonic framework build number, source commit and final
archive checksum. The complete dynamic XCFramework includes matching dSYMs and
model/privacy resources. Approved Apple Distribution signing with secure timestamp
precedes the one release ZIP/checksum; qualification and promotion use those same
bytes without rebuilding or re-signing.

Documentation snapshots must identify their version/source. Development docs must
be labelled separately. A latest-release pointer advances only when the matching
release is available. Corrections must be visible; newer API guidance must not
silently replace a historical contract. GitHub release and Pages deployment are
coordinated steps, without an atomic-publication promise.

The [qualification amendment](https://github.com/Folio-Suite/UndoKit/issues/57)
accepts clean declared-architecture builds without dedicated Intel execution.
Actual floor/current OS behavioral tests remain required using appropriate
runners, simulators, VMs or hardware. Physical tests address specific unresolved
behaviors rather than a blanket device matrix. Binary archive/export/symbolication
evidence remains separate. Qualification names its source/artifact/configuration,
environment and limitations. The development migration suite terminates and
restarts a real process at four points in the 0.2.0 handoff on macOS. Other
termination scenarios and release-matrix results require their own evidence.

## Get help safely

Use the repository's GitHub Issues for a small fictional reproduction. Include
UndoKit version/build or source commit, package/project/XCFramework route,
embedded/shared installation, device/model/architecture, OS/build, Xcode/Swift
versions and language mode, configuration, expected/actual behavior and sanitized
diagnostics. Do not upload real host databases, user content or raw payloads.

Suspected vulnerabilities use the verified private route in SECURITY.md rather
than public issues, discussions or PRs. Support for the latest published beta is
best effort, without a response-time guarantee or routine backports; older versions
receive upgrade guidance. That support policy does not weaken the forward
persisted-history continuity contract. Reports outside the qualified matrix do not
extend support.
