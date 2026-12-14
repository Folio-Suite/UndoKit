// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

package enum PreparedManifest {
    package enum DeliveryKind: String {
        case command, undo, redo
    }

    package struct Transaction {
        let scope: UUID
        let generation: UUID
        let sequence: Int64
        let command: UUID
        let kind: DeliveryKind
        let recordsAction: Bool
        let memberCount: Int64

        package init(scope: UUID, generation: UUID, sequence: Int64, command: UUID,
                     kind: DeliveryKind, recordsAction: Bool, memberCount: Int64) {
            self.scope = scope
            self.generation = generation
            self.sequence = sequence
            self.command = command
            self.kind = kind
            self.recordsAction = recordsAction
            self.memberCount = memberCount
        }
    }

    package struct Member {
        let id: UUID
        let version: Int64
        let family: String
        let payload: Data

        package init(id: UUID, version: Int64, family: String, payload: Data) {
            self.id = id
            self.version = version
            self.family = family
            self.payload = payload
        }
    }

    private struct InvalidManifest: Error {}

    private static let headerSize = 30
    private static let digestSize = SHA256.byteCount
    private static let memberLimit = 1_000
    private static let familyLimit = 256
    private static let payloadLimit = 64 * 1024 * 1024

    // The persisted format has a fixed header per member: UUID(16), version(8),
    // UTF-8 family length(2), and opaque payload length(4). Integers are big-endian.
    // Each header precedes its family and payload. The trailing SHA-256 binds the
    // entire ordered group to its original transaction.
    package static func encode(_ members: [Member], for transaction: Transaction) throws -> Data {
        let count = try checkedCount(transaction)
        guard members.count == count else { throw InvalidManifest() }
        var ids = Set<UUID>(minimumCapacity: count)
        var payloadBytes = 0
        var familyBytes = 0
        for member in members {
            let size = member.family.utf8.count
            guard member.version > 0, (1...familyLimit).contains(size),
                  member.payload.count <= payloadLimit - payloadBytes,
                  ids.insert(member.id).inserted else { throw InvalidManifest() }
            payloadBytes += member.payload.count
            familyBytes += size
        }

        var bytes = Data(capacity: count * headerSize + familyBytes + payloadBytes + digestSize)
        for member in members {
            withUnsafeBytes(of: member.id.uuid) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: member.version.bigEndian) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(member.family.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(member.payload.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: member.family.utf8)
            bytes.append(member.payload)
        }
        let checksum = bytes.withUnsafeBytes { digest($0, for: transaction) }
        bytes.append(contentsOf: checksum)
        return bytes
    }

    /// Verifies the complete stored framing and returns the identities in delivery order.
    /// The format ceilings are independent of any current admission limits.
    package static func verify(_ bytes: Data, for transaction: Transaction) throws -> [UUID] {
        let count = try checkedCount(transaction)
        let maximumSize = digestSize + count * (headerSize + familyLimit) + payloadLimit
        guard bytes.count >= digestSize + count * (headerSize + 1), bytes.count <= maximumSize else {
            throw InvalidManifest()
        }

        return try bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let body = UnsafeRawBufferPointer(rebasing: raw.dropLast(digestSize))
            guard digest(body, for: transaction).elementsEqual(raw.suffix(digestSize)) else {
                throw InvalidManifest()
            }
            return try orderedIDs(in: body, count: count)
        }
    }

    private static func checkedCount(_ transaction: Transaction) throws -> Int {
        guard (1...Int64(memberLimit)).contains(transaction.memberCount) else { throw InvalidManifest() }
        return Int(transaction.memberCount)
    }

    private static func digest(_ body: UnsafeRawBufferPointer, for transaction: Transaction) -> SHA256.Digest {
        let binding = "\(transaction.scope):\(transaction.generation):\(transaction.sequence):\(transaction.command):" +
            "\(transaction.kind.rawValue):\(transaction.recordsAction):\(transaction.memberCount)"
        var hash = SHA256()
        hash.update(data: Data(binding.utf8))
        hash.update(bufferPointer: body)
        return hash.finalize()
    }

    private static func orderedIDs(in body: UnsafeRawBufferPointer, count: Int) throws -> [UUID] {
        var ids = [UUID]()
        ids.reserveCapacity(count)
        var seen = Set<UUID>(minimumCapacity: count)
        var offset = 0
        var payloadBytes = 0
        for _ in 0..<count {
            guard body.count - offset >= headerSize else { throw InvalidManifest() }
            let id = UUID(uuid: body.loadUnaligned(fromByteOffset: offset, as: uuid_t.self))
            let version = Int64(bigEndian: body.loadUnaligned(fromByteOffset: offset + 16, as: Int64.self))
            let familyLength = Int(UInt16(bigEndian: body.loadUnaligned(fromByteOffset: offset + 24, as: UInt16.self)))
            let payloadLength = UInt32(bigEndian: body.loadUnaligned(fromByteOffset: offset + 26, as: UInt32.self))
            offset += headerSize
            guard version > 0, (1...familyLimit).contains(familyLength),
                  let length = Int(exactly: payloadLength), length <= payloadLimit - payloadBytes,
                  familyLength + length <= body.count - offset, seen.insert(id).inserted else {
                throw InvalidManifest()
            }
            let family = body[offset..<(offset + familyLength)]
            // Validate the UTF-8 scalars in place, including any BOM or embedded NUL.
            let invalidFamily = transcode(family.makeIterator(), from: UTF8.self, to: UTF8.self,
                                          stoppingOnError: true, into: { _ in })
            guard !invalidFamily else { throw InvalidManifest() }
            offset += familyLength + length
            payloadBytes += length
            ids.append(id)
        }
        guard offset == body.count else { throw InvalidManifest() }
        return ids
    }
}
