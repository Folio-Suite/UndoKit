// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
internal import UndoKitHistoryIntegrity

extension HistoryPayload {
    var integrity: IntegrityPayload {
        IntegrityPayload(family: family, version: Int64(version), bytes: data)
    }
}

extension HistoryScopeStorage {
    typealias CompensationPayloadRole = CompensationPlacement.Direction

    func retainedMember(on row: HistoryActionRecord, in group: HistoryOperationRecord,
                        transactionKey: String, ordinal: Int, role: CompensationPayloadRole) throws -> HistoryMember {
        guard let raw = row.memberID, let id = UUID(uuidString: raw), row.group == group,
              row.ordinal == Int64(ordinal), row.transactionKey == transactionKey else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        return HistoryMember(id: id, payload: try payload(on: row, role: role))
    }

    func actionKey(for group: HistoryOperationRecord, ordinal: Int, member: UUID) throws -> String {
        guard group.scopeKey == scope.uuidString, let raw = group.commandID, let command = UUID(uuidString: raw),
              let placement = CompensationPlacement(scope: scope, command: command,
                                                     ordinal: Int64(ordinal), member: member) else {
            throw HistoryFailure(.corruptHistory, stage: .finalization, disposition: .suspended)
        }
        return placement.actionKey
    }

    private func placement(on row: HistoryActionRecord) throws -> CompensationPlacement {
        guard let group = row.group, group.scopeKey == scope.uuidString,
              let kind = group.kind, HistoryDeliveryKind(rawValue: kind) != nil, row.kind == kind,
              let raw = group.commandID, let command = UUID(uuidString: raw),
              row.transactionKey == records.transactionKey(command), row.ordinal < group.memberCount,
              let member = row.memberID.flatMap(UUID.init(uuidString:)),
              let placement = CompensationPlacement(scope: scope, command: command,
                                                     ordinal: row.ordinal, member: member),
              row.key == placement.actionKey else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        return placement
    }

    // A binary UTF-8 field round-trips every permitted family, including a leading BOM or embedded NUL.
    func storedFamily(_ bytes: Data?) throws -> String {
        guard let bytes, let family = Self.exactUTF8(bytes) else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        return family
    }

    // Foundation's failable UTF-8 decoder strips a leading BOM, which can be part of a family name.
    static func exactUTF8<Bytes: Collection>(_ bytes: Bytes) -> String? where Bytes.Element == UInt8 {
        let text = String(decoding: bytes, as: Unicode.UTF8.self)
        return text.utf8.elementsEqual(bytes) ? text : nil
    }

    private func validatedPayload(family: Data?, version: Int64, data: Data?,
                                  storedDigest: Data?, digest: (IntegrityPayload) -> Data) throws -> HistoryPayload {
        guard let data else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        let payload = HistoryPayload(family: try storedFamily(family), version: Int(version), data: data)
        guard storedDigest == digest(payload.integrity) else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        return payload
    }

    func payload(on row: HistoryActionRecord, role: CompensationPayloadRole) throws -> HistoryPayload {
        let placement = try placement(on: row)
        let digest = { (value: IntegrityPayload) in
            value.compensationDigest(at: placement, direction: role)
        }
        switch role {
        case .undo:
            return try validatedPayload(family: row.undoFamily, version: row.undoVersion, data: row.undoPayload,
                                        storedDigest: row.undoDigest, digest: digest)
        case .redo:
            return try validatedPayload(family: row.redoFamily, version: row.redoVersion, data: row.redoPayload,
                                        storedDigest: row.redoDigest, digest: digest)
        }
    }

    func checkpointDigest(_ payload: HistoryPayload) -> Data { payload.integrity.checkpointDigest }

    func checkpointPayload(on row: HistoryCheckpointRecord) throws -> HistoryPayload {
        try validatedPayload(family: row.family, version: row.version, data: row.state,
                             storedDigest: row.stateDigest) { $0.checkpointDigest }
    }

    func presentationPayload(on row: HistoryOperationRecord) throws -> HistoryPayload {
        return try validatedPayload(family: row.presentationFamily,
            version: row.presentationVersion?.int64Value ?? 0, data: row.presentationPayload,
            storedDigest: row.presentationDigest) { $0.presentationDigest }
    }

    func putPresentation(_ payload: HistoryPayload, on row: HistoryOperationRecord) {
        row.presentationFamily = Data(payload.family.utf8)
        row.presentationVersion = NSNumber(value: payload.version)
        row.presentationPayload = payload.data
        row.presentationDigest = payload.integrity.presentationDigest
    }

    func put(_ payload: HistoryPayload, on row: HistoryActionRecord, role: CompensationPayloadRole) throws {
        let digest = try payload.integrity.compensationDigest(at: placement(on: row), direction: role)
        switch role {
        case .undo:
            row.undoFamily = Data(payload.family.utf8)
            row.undoVersion = Int64(payload.version)
            row.undoPayload = payload.data
            row.undoDigest = digest
        case .redo:
            row.redoFamily = Data(payload.family.utf8)
            row.redoVersion = Int64(payload.version)
            row.redoPayload = payload.data
            row.redoDigest = digest
        }
    }
}
