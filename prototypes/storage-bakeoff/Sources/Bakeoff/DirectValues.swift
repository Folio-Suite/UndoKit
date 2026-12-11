// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UndoKit

// SQLite owns the transaction and relationships. The two opaque group bodies are independent
// so neither a stage change nor publishing the group rewrites its accepted payload.
struct DirectPayload: Codable {
    let family: Data
    let version: Int
    let data: Data

    init(_ value: HistoryPayload) {
        family = Data(value.family.utf8)
        version = value.version
        data = value.data
    }
    var payload: HistoryPayload { HistoryPayload(family: String(decoding: family, as: UTF8.self), version: version, data: data) }
}

struct DirectMember: Codable {
    let id: UUID
    let payload: DirectPayload

    init(_ member: HistoryMember) {
        id = member.id
        payload = DirectPayload(member.payload)
    }
}

struct DirectResource: Codable {
    let store: UUID
    let key: Data
    let version: Data?

    init(_ reference: HistoryObjectReference) {
        store = reference.storeID
        key = Data(reference.objectKey.utf8)
        version = reference.versionKey.map { Data($0.utf8) }
    }
    var reference: HistoryObjectReference {
        HistoryObjectReference(storeID: store, objectKey: String(decoding: key, as: UTF8.self), versionKey: version.map { String(decoding: $0, as: UTF8.self) })
    }
}

struct DirectEffect: Codable {
    let id: UUID
    let undo: DirectPayload
    let redo: DirectPayload
    let resources: [DirectResource]

    init(_ value: HistoryEffect) {
        id = value.memberID
        undo = DirectPayload(value.undo)
        redo = DirectPayload(value.redo)
        resources = value.resources.map(DirectResource.init)
    }
    var effect: HistoryEffect {
        HistoryEffect(memberID: id, undo: undo.payload, redo: redo.payload, resources: resources.map(\.reference))
    }
}

struct DirectOperation {
    let token: HistoryToken
    let stage: String
    let kind: HistoryDeliveryKind
    let count: Int
    let source: Int64
    let origin: UUID?
    let recording: Bool

    init(scope: UUID, generation: UUID, row: [SQLValue]) throws {
        guard row.count == 8, case .int(let seq) = row[0], seq > 0, case .text(let command) = row[1],
              let id = UUID(uuidString: command), case .text(let stage) = row[2],
              case .text(let role) = row[3], let kind = HistoryDeliveryKind(rawValue: role),
              case .int(let count) = row[4], count >= 0, count <= 1000, case .int(let source) = row[5],
              case .int(let recording) = row[7], recording == 0 || recording == 1 else { throw directCorrupt() }
        token = HistoryToken(scope: scope, generation: generation, sequence: seq, command: id)
        self.stage = stage
        self.kind = kind
        self.count = Int(count)
        self.source = source
        self.recording = recording == 1
        if case .text(let value) = row[6], let id = UUID(uuidString: value) { origin = id }
        else if row[6] == .null { origin = nil }
        else { throw directCorrupt() }
    }

    var receipt: HistoryReceipt { HistoryReceipt(token: token, groupID: token.command) }

    func digest(_ data: Data, role: String) -> Data {
        var hash = SHA256()
        // Bind evidence to this scope, receipt, structural role and member count.
        let key = "\(token.scope)/\(token.generation)/\(token.sequence)/\(token.command)/\(kind.rawValue)/\(source)/\(origin?.uuidString ?? "")/\(count)/\(recording)/\(role)/"
        hash.update(data: Data(key.utf8))
        hash.update(data: data)
        return Data(hash.finalize())
    }
}

func directCorrupt() -> HistoryFailure {
    HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
}

func directMismatch() -> HistoryFailure {
    HistoryFailure(.identityConflict, stage: .admission, disposition: .suspended,
                   underlyingDescription: "The document and history have different accepted receipts.")
}

func directValidate(_ values: [HistoryMember], limits: HistoryLimits) -> Bool {
    !values.isEmpty && values.count <= limits.maxMembers && Set(values.map(\.id)).count == values.count
    && values.allSatisfy { directValid($0.payload, limits) }
    && values.reduce(0) { $0 + $1.payload.data.count } <= limits.maxPayloadBytes
}

private func directValid(_ payload: HistoryPayload, _ limits: HistoryLimits) -> Bool {
    !payload.family.isEmpty && payload.family.utf8.count <= 256 && payload.version > 0
    && payload.data.count <= limits.maxPayloadBytes
}

func directValidate(_ effects: [HistoryEffect], ids: [UUID], limits: HistoryLimits) -> Bool {
    guard effects.map(\.memberID) == ids, Set(ids).count == ids.count,
          effects.allSatisfy({ directValid($0.undo, limits) && directValid($0.redo, limits) }),
          effects.reduce(0, { $0 + $1.undo.data.count + $1.redo.data.count }) <= 2 * limits.maxPayloadBytes
    else { return false }
    var referenceCount = 0, referenceBytes = 0
    for effect in effects {
        guard effect.resources.count <= 1000, Set(effect.resources).count == effect.resources.count else { return false }
        for ref in effect.resources {
            guard !ref.objectKey.isEmpty, ref.objectKey.utf8.count <= 512,
                  ref.versionKey.map({ !$0.isEmpty && $0.utf8.count <= 256 }) ?? true else { return false }
            referenceCount += 1
            referenceBytes += 64 + ref.objectKey.utf8.count + (ref.versionKey?.utf8.count ?? 0)
        }
    }
    return referenceCount <= 10_000 && referenceBytes <= limits.maxPayloadBytes
}
