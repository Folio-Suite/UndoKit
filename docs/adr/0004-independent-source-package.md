<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Independent source package

Swift Package Manager defines the source build and test workflow.
The standalone Xcode project also builds the native framework and distribution
archives. Neither route inherits Folio Suite settings.

The package exports one dynamic library. An app and its domain frameworks
must share one runtime so that a history owner and its Swift types have a
single identity in the process. Include the compiled model and privacy
resources from the same build. See [private persistence](0009-private-persistence.md)
for the resource layout and [installation](../installation.md) for consumer setup.

[ADR 0005](0005-preview-source-and-project-platforms.md) extended the original
Mac package to iOS and iPadOS. [ADR 0008](0008-os-behavioral-qualification.md)
defines the separate architecture and runtime evidence requirements.
