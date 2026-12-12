// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

extension HistoryScopeStorage {
    // The model identifies this format. Each submitted member is UUID(16), version(8),
    // UTF-8 length(2), payload length(4), then family and opaque input bytes. Integers are big-endian.
    // The trailing SHA-256 binds the entire ordered group to its original transaction.
    func prepareManifest(_ members: [HistoryMember], on operation: HistoryOperationRecord) throws {
        let capacity = members.reduce(32) { $0 + 30 + $1.payload.family.utf8.count + $1.payload.data.count }
        var bytes = Data(capacity: capacity)
        for member in members {
            let payload = member.payload
            withUnsafeBytes(of: member.id.uuid) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: Int64(payload.version).bigEndian) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(payload.family.utf8.count).bigEndian) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt32(payload.data.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: payload.family.utf8)
            bytes.append(payload.data)
        }
        let checksum = try manifestDigest(bytes, operation: operation)
        bytes.append(contentsOf: checksum)
        operation.preparedManifest = bytes
    }

    private func manifestDigest(_ body: Data, operation: HistoryOperationRecord) throws -> SHA256.Digest {
        let token = try token(for: operation)
        guard operation.scopeKey == scope.uuidString,
              let kind = operation.kind.flatMap(HistoryDeliveryKind.init(rawValue:))
        else { throw invalidManifest }
        let key = "\(token.scope):\(token.generation):\(token.sequence):\(token.command):" +
            "\(kind.rawValue):\(operation.recordsAction):\(operation.memberCount)"
        var hash = SHA256()
        hash.update(data: Data(key.utf8))
        hash.update(data: body)
        return hash.finalize()
    }

    private var invalidManifest: HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
    }

    func preparedIDs(_ operation: HistoryOperationRecord) throws -> [UUID] {
        // Recovery uses the format's hard ceilings. The current admission limits may be lower
        // than those under which this manifest was persisted.
        let ceiling = 64 * 1024 * 1024
        let count = operation.memberCount
        guard (1...1000).contains(count), let bytes = operation.preparedManifest,
              bytes.count >= 32 + Int(count) * 31, bytes.count <= 32 + Int(count) * 286 + ceiling
        else { throw invalidManifest }
        let body = bytes.dropLast(32)
        guard try manifestDigest(body, operation: operation).elementsEqual(bytes.suffix(32)) else {
            throw invalidManifest
        }
        return try body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // Recovery compares member identities and order. Validate the full encoding without
            // allocating copies of the submitted payloads.
            var ids = [UUID](), offset = 0, payloadBytes = 0
            ids.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard raw.count - offset >= 30 else { throw invalidManifest }
                let id = UUID(uuid: raw.loadUnaligned(fromByteOffset: offset, as: uuid_t.self))
                let version = Int64(bigEndian: raw.loadUnaligned(fromByteOffset: offset+16, as: Int64.self))
                let familyBytes = Int(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: offset+24, as: UInt16.self)))
                let length = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: offset+26, as: UInt32.self)))
                offset += 30
                guard version > 0, (1...256).contains(familyBytes), familyBytes + length <= raw.count - offset,
                      length <= ceiling - payloadBytes else { throw invalidManifest }
                let family = raw[offset..<offset+familyBytes]
                guard Self.exactUTF8(family) != nil else { throw invalidManifest }
                offset += familyBytes + length
                payloadBytes += length
                ids.append(id)
            }
            guard offset == raw.count, Set(ids).count == ids.count else { throw invalidManifest }
            return ids
        }
    }
}
