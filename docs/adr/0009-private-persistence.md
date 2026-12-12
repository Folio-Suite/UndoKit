<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Private Core Data implementation

Accepted on 2026-12-11.

Core Data generates public declarations alongside the managed properties.
Generating those declarations in UndoKit would let the model change the
client API. Maintaining a second handwritten list of properties would make
each schema change depend on keeping two descriptions in sync.

Generate the current model's Category/Extension sources in UndoKitPersistence.
Keep the package-scoped managed object classes there with their stable
Objective-C names. This target owns the compiled models, container, record
queries, store files and migration mechanics. UndoKit owns transaction and
retention policy, host decisions, and conversion of persisted domain values.
Its internal code can work with records on the store context. No managed
record, context or model belongs in the client interface.

Preserve the [single dynamic product](0004-independent-source-package.md).
SwiftPM links the implementation target into UndoKit and supplies its resource
bundle. The native framework links a static library, embeds the compiled model
and privacy manifest, and hides the implementation import from its Swift
interface. Clients need only UndoKit. The compiled model remains a readable
runtime resource.

Check the boundary using external Swift clients, including clients that have
only the distributed public interface. Exercise opening and migration through
the supported store API.
