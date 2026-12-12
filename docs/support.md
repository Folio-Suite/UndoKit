<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit support policy

Maintenance and security fixes target the latest stable release on a best-effort
basis. Until the first stable release ships, the latest published beta receives
that support. Older releases receive upgrade guidance as practical. Response
times and backports are at maintainer discretion. Use the [release list](https://github.com/Folio-Suite/UndoKit/releases)
and the matching release notes to identify the current version, supported
environments and known limitations.

## Plan an upgrade

**Public API.** Stable patch releases preserve public source compatibility and
documented behavior. Stable minor releases may add compatible APIs. Breaking
public API changes require a major version from `1.0.0` onward. Minor `0.x`
releases may change APIs with migration notes. Check the target version's notes
for source changes and the [installation guide](installation.md) for compiler
and installation requirements.

**Persisted History.** The published `0.2.0` beta is the baseline for supported
histories. These histories remain usable in newer supported releases directly
or through a supported migration or staged upgrade path. Use the host-authorized
procedure in [history compatibility](history-compatibility.md), keep the original
recoverable, and verify the new history with its matching host state and receipts
before resuming edits. Keep the codecs and resources the host needs to interpret
retained History. If an older version is needed after migration, restore a
coherent pre-upgrade copy of the host state, resources and History. A format
mismatch calls for preserving the original and investigating the opening error.

## Get help

Use [GitHub Issues](https://github.com/Folio-Suite/UndoKit/issues) for bugs and
feature requests. Include the release version and framework build or source
commit, installation route, OS, device and architecture, Xcode and Swift
versions, and the expected and observed results. Share a small fictional
reproduction and sanitized diagnostics. Keep host databases, user content and
raw payloads private. Maintainers may consider reports from environments outside
the qualified matrix as time permits.

Report suspected vulnerabilities privately using [the security policy](../SECURITY.md).
