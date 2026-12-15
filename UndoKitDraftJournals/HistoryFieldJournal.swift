// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Recovery evidence ties a draft and any prepared Command to one field mapping
/// in a specific working copy and History Generation.
package struct HistoryFieldJournal: Codable {
    package let format: Int
    package let scope: UUID
    package let workingIdentity: UUID
    package let generation: UUID
    package let field: String
    package let mapping: String
    package let codec: String
    package let configuration: Data
    package let version: Int
    package let base: Data
    package let revision: Data
    package let proposed: Data
    package let composing: Bool
    package let prepared: HistoryPreparedEvidence.Command?
    package let rejected: Bool

    package init(
        format: Int, scope: UUID, workingIdentity: UUID, generation: UUID,
        field: String, mapping: String, codec: String, configuration: Data, version: Int,
        base: Data, revision: Data, proposed: Data, composing: Bool, prepared: HistoryPreparedEvidence.Command?,
        rejected: Bool
    ) {
        self.format = format
        self.scope = scope
        self.workingIdentity = workingIdentity
        self.generation = generation
        self.field = field
        self.mapping = mapping
        self.codec = codec
        self.configuration = configuration
        self.version = version
        self.base = base
        self.revision = revision
        self.proposed = proposed
        self.composing = composing
        self.prepared = prepared
        self.rejected = rejected
    }
}
