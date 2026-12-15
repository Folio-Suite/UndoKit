// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
internal import UndoKitHistoryIntegrity

extension HistoryScopeStorage {
    func prepareManifest(_ members: [HistoryMember], on operation: HistoryOperationRecord) throws {
        let transaction = try manifestTransaction(for: operation)
        let inputs = members.map { member in
            PreparedManifest.Member(id: member.id, version: Int64(member.payload.version),
                                    family: member.payload.family, payload: member.payload.data)
        }
        do {
            operation.preparedManifest = try PreparedManifest.encode(inputs, for: transaction)
        } catch {
            throw invalidManifest
        }
    }

    func preparedIDs(_ operation: HistoryOperationRecord) throws -> [UUID] {
        let transaction = try manifestTransaction(for: operation)
        guard let bytes = operation.preparedManifest else { throw invalidManifest }
        do {
            return try PreparedManifest.verify(bytes, for: transaction)
        } catch {
            throw invalidManifest
        }
    }

    private func manifestTransaction(for operation: HistoryOperationRecord) throws -> PreparedManifest.Transaction {
        guard operation.scopeKey == scope.uuidString,
              let kind = operation.kind.flatMap(PreparedManifest.DeliveryKind.init(rawValue:)),
              let token = try? token(for: operation) else { throw invalidManifest }
        return PreparedManifest.Transaction(scope: token.scope, generation: token.generation,
                                            sequence: token.sequence, command: token.command, kind: kind,
                                            recordsAction: operation.recordsAction, memberCount: operation.memberCount)
    }

    private var invalidManifest: HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended)
    }
}
