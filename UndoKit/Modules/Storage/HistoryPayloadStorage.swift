// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import CryptoKit
import Foundation

extension HistoryScopeStorage {
    enum CompensationPayloadRole { case undo, redo }

    func retainedMember(on row: HistoryActionRecord, in group: HistoryOperationRecord,
                        transactionKey: String, ordinal: Int, role: CompensationPayloadRole) throws -> HistoryMember {
        guard let raw = row.memberID, let id = UUID(uuidString: raw), row.group == group,
              row.ordinal == Int64(ordinal), row.transactionKey == transactionKey,
              row.key == "\(transactionKey):\(ordinal):\(id.uuidString)",
              let kind = group.kind, HistoryDeliveryKind(rawValue: kind) != nil, row.kind == kind else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        return HistoryMember(id: id, payload: try payload(on: row, role: role))
    }

    // A binary UTF-8 field round-trips every permitted family, including a leading BOM or embedded NUL.
    func storedFamily(_ bytes: Data?) throws -> String {
        guard let bytes else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        let family = String(decoding: bytes, as: UTF8.self)
        guard family.utf8.elementsEqual(bytes) else {
            throw HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
        }
        return family
    }

    private func validatedPayload(family: Data?, version: Int64, data: Data?,
                                  storedDigest: Data?, binding: String? = nil) throws -> HistoryPayload {
        guard let data else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        let payload = HistoryPayload(family: try storedFamily(family), version: Int(version), data: data)
        guard storedDigest == digest(payload, binding: binding) else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        return payload
    }

    func payload(on row: HistoryActionRecord, role: CompensationPayloadRole) throws -> HistoryPayload {
        switch role {
        case .undo:
            return try validatedPayload(family: row.undoFamily,
                version: row.undoVersion, data: row.undoPayload, storedDigest: row.undoDigest, binding: "undo:\(row.key ?? "")")
        case .redo:
            return try validatedPayload(family: row.redoFamily,
                version: row.redoVersion, data: row.redoPayload, storedDigest: row.redoDigest, binding: "redo:\(row.key ?? "")")
        }
    }

    func presentationPayload(on row: HistoryOperationRecord) throws -> HistoryPayload {
        return try validatedPayload(family: row.presentationFamily,
            version: row.presentationVersion?.int64Value ?? 0, data: row.presentationPayload,
            storedDigest: row.presentationDigest)
    }

    func putPresentation(_ payload: HistoryPayload, on row: HistoryOperationRecord) {
        row.presentationFamily = Data(payload.family.utf8)
        row.presentationVersion = NSNumber(value: payload.version)
        row.presentationPayload = payload.data
        row.presentationDigest = digest(payload)
    }

    func put(_ payload: HistoryPayload, on row: HistoryActionRecord, role: CompensationPayloadRole) {
        switch role {
        case .undo:
            row.undoFamily = Data(payload.family.utf8)
            row.undoVersion = Int64(payload.version)
            row.undoPayload = payload.data
            row.undoDigest = digest(payload, binding: "undo:\(row.key ?? "")")
        case .redo:
            row.redoFamily = Data(payload.family.utf8)
            row.redoVersion = Int64(payload.version)
            row.redoPayload = payload.data
            row.redoDigest = digest(payload, binding: "redo:\(row.key ?? "")")
        }
    }

    func digest(_ payload: HistoryPayload, binding: String? = nil) -> Data {
        // Framing allows any UTF-8 family (including NUL) and any payload bytes.
        var hash = SHA256()
        // Action keys contain the scope, Command, ordinal and member UUID. Bind the direction
        // too so swapping two intact payload/digest pairs cannot redirect an Undo or Redo.
        if let binding { hash.update(data: Data((binding + "\0").utf8)) }
        var header = withUnsafeBytes(of: Int64(payload.version).bigEndian) { Data($0) }
        withUnsafeBytes(of: UInt64(payload.family.utf8.count).bigEndian) { header.append(contentsOf: $0) }
        header.append(contentsOf: payload.family.utf8)
        hash.update(data: header)
        hash.update(data: payload.data)
        return Data(hash.finalize())
    }
}
