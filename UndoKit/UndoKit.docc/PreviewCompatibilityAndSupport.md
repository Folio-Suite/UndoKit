# Compatibility and support

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Check the supported history upgrade, the version you use, and its qualification.

## Beta promises

The published 0.2.0 history format is the supported upgrade baseline. Tagged
0.1.0 and experimental stores are outside that migration contract. Opening an
unsupported format refuses the store and preserves its history.

From 1.0, public API or persisted-compatibility breaks require a major release
with a supported forward migration or documented staged upgrade. Forward
compatibility for supported retained History depends on the host preserving the
codecs and resources needed to interpret it. The supported path is forward. For
rollback, keep matching copies of the original history, host data, and resources.

Opening a 0.2.0 store with the 1.0 source reports `migrationRequired`. Close writers,
coordinate both history paths and the host document, then call
``HistoryStore/migrate(from:to:workingIdentity:)`` with a new destination. UndoKit
validates and publishes the converted store before retiring the original SQLite
family to the source filename with `.retired` appended. An interruption can leave a
valid destination with retirement pending. Retry with the same paths and working
identity. Reopen with the document's existing receipts before accepting edits.
The host retains responsibility for its document format, codecs, and resources.

### Cleaning up after migration

Keep the entire `.retired` folder through any migration retry. It can restore
the pre-upgrade history when paired with the host document and resources from
the same point in time. It contains no later edits.

Once migration succeeds, the document reopens with its receipts, and the app
has saved the new history location, the host can delete that specific folder
when it no longer needs the rollback point. Use the document's normal file
coordination. Future launches should open the new history directly.

> Warning: Deleting the rollback archive in iCloud Drive also removes it from
> other synced devices.

## Release identity and evidence

A published release records its immutable three-part tag, framework build number,
source commit, and final archive checksum. The dynamic XCFramework includes matching
dSYMs and model and privacy resources. Use the exact signed archive covered by the
release evidence. See <doc:InstallingUndoKit> for artifact verification.

Use the documentation snapshot for your selected version or source commit.
These guides describe the 1.0 source API. Check qualification separately for the
exact candidate or published artifact.

The [qualification amendment](https://github.com/Folio-Suite/UndoKit/issues/57)
accepts clean declared-architecture builds without dedicated Intel execution.
Actual floor/current OS behavioral tests remain required using appropriate
runners, simulators, VMs or hardware. Physical tests address specific unresolved
behaviors rather than a blanket device matrix. Binary archive/export/symbolication
evidence remains separate. Qualification names its source/artifact/configuration,
environment and limitations. Migration interruption checks qualify only the
measured handoff points and environments. Consult the release's evidence for
applicable operating systems, native editing, and termination scenarios.

## Get help safely

Use the repository's GitHub Issues for a small fictional reproduction. Include
UndoKit version/build or source commit, package/project/XCFramework route,
embedded/shared installation, device/model/architecture, OS/build, Xcode/Swift
versions and language mode, configuration, expected/actual behavior and sanitized
diagnostics. Do not upload real host databases, user content or raw payloads.

Report suspected vulnerabilities privately. [Repository security policy](https://github.com/Folio-Suite/UndoKit/blob/main/SECURITY.md)

Support targets the latest stable release, or the latest published beta until the
first stable release is published. Maintenance is best effort. Response times and
backports are discretionary. For an older version, include the upgrade path you
tried and any issue opening its supported retained History.
