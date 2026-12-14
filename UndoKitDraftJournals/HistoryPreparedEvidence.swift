// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Encodes prepared intent without rerunning the host’s field mapping.
/// Recovery can carry forward the original Command identity, member order,
/// payload bytes, and fingerprint when a host outcome needs to be resolved.
package enum HistoryPreparedEvidence {
    package struct Payload: Codable {
        package let family: String
        package let version: Int
        package let data: Data

        package init(family: String, version: Int, data: Data) {
            self.family = family
            self.version = version
            self.data = data
        }
    }
    package struct Member: Codable {
        package let id: UUID
        package let payload: Payload

        package init(id: UUID, payload: Payload) {
            self.id = id
            self.payload = payload
        }
    }
    package struct Command: Codable {
        package let id: UUID
        package let fingerprint: Data
        package let members: [Member]
        package let restorationOrigin: UUID?
        package let presentation: Payload?
        package let expectedGeneration: UUID?

        package init(
            id: UUID, fingerprint: Data, members: [Member], restorationOrigin: UUID?, presentation: Payload?,
            expectedGeneration: UUID?
        ) {
            self.id = id
            self.fingerprint = fingerprint
            self.members = members
            self.restorationOrigin = restorationOrigin
            self.presentation = presentation
            self.expectedGeneration = expectedGeneration
        }
    }
}
