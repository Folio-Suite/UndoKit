// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// The same canonical identifier is used for the Action record and both compensation digests.
package struct CompensationPlacement {
    package enum Direction: String { case undo, redo }

    package let actionKey: String

    package init?(scope: UUID, command: UUID, ordinal: Int64, member: UUID) {
        guard (0..<1000).contains(ordinal) else { return nil }
        actionKey = "\(scope):\(command):\(ordinal):\(member)"
    }
}

package struct IntegrityPayload {
    private let family: String
    private let version: Int64
    private let bytes: Data

    package init(family: String, version: Int64, bytes: Data) {
        self.family = family
        self.version = version
        self.bytes = bytes
    }

    package func compensationDigest(at placement: CompensationPlacement,
                                    direction: CompensationPlacement.Direction) -> Data {
        var hash = SHA256()
        hash.update(data: Data("\(direction.rawValue):\(placement.actionKey)\0".utf8))
        return framedDigest(hash)
    }

    // Separate entry points preserve the published framing without a generic unbound default.
    package var presentationDigest: Data { framedDigest(SHA256()) }
    package var checkpointDigest: Data { framedDigest(SHA256()) }

    /// Verify V1 before converting a record. New writes always use the framed representation.
    package func matchesLegacyDigest(_ expected: Data) -> Bool {
        var hash = SHA256()
        hash.update(data: Data("\(family)\0\(version)\0".utf8))
        hash.update(data: bytes)
        return expected.elementsEqual(hash.finalize())
    }

    private func framedDigest(_ prefix: SHA256) -> Data {
        var hash = prefix
        var header = withUnsafeBytes(of: version.bigEndian) { Data($0) }
        withUnsafeBytes(of: UInt64(family.utf8.count).bigEndian) { header.append(contentsOf: $0) }
        header.append(contentsOf: family.utf8)
        hash.update(data: header)
        hash.update(data: bytes)
        return Data(hash.finalize())
    }
}
