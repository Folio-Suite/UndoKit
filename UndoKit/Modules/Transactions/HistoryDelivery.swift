// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    func execute(_ request: Request) async -> HistoryResult {
        do {
            guard !store.writeFailed else {
                return .failure(HistoryFailure(.storage, stage: .admission, disposition: .suspended))
            }
            let scopeRow = try history.scopeRecord()
            guard !scopeRow.suspended else {
                return .failure(HistoryFailure(.unresolved, stage: .reconciliation, disposition: .suspended))
            }
            try validateGeneration(for: request, scopeRow: scopeRow)
            switch request {
            case .settle: return .noChange
            case .command(let command):
                return await execute(command: command, kind: .command, targetGroup: nil)
            case .undo: return try await executeAvailableInverse(kind: .undo, scopeRow: scopeRow)
            case .redo: return try await executeAvailableInverse(kind: .redo, scopeRow: scopeRow)
            }
        } catch let failure as HistoryFailure where failure.disposition == .suspended {
            suspend()
            return .failure(failure)
        } catch let failure as HistoryFailure where failure.cause == .identityConflict {
            return .failure(failure)
        } catch {
            return .failure(HistoryFailure(.storage, stage: .admission, disposition: .usable))
        }
    }

    private func executeAvailableInverse(
        kind: HistoryDeliveryKind, scopeRow: HistoryScopeRecord
    ) async throws -> HistoryResult {
        if history.tracksHeads(scopeRow) {
            let key = kind == .undo ? history.undoHead(scopeRow) : scopeRow.redoHeadKey
            guard let group = try history.headGroup(key: key, state: kind == .undo ? "applied" : "undone") else {
                return .noChange
            }
            return await executeInverse(target: group, kind: kind)
        }
        switch try positionPolicy.eligibleInverse(for: kind, retained: history.positionGroups()) {
        case .session(let group): return await executeSessionInverse(group, kind: kind)
        case .retained(let group): return await executeInverse(target: group, kind: kind)
        case nil: return .noChange
        }
    }

    private func validateGeneration(for request: Request, scopeRow: HistoryScopeRecord) throws {
        let boundGeneration: UUID?
        switch request {
        case .settle: boundGeneration = nil
        case .command(let command): boundGeneration = command.expectedGeneration
        case .undo(let generation), .redo(let generation): boundGeneration = generation
        }
        if try scopeRow.requiresGenerationBinding && boundGeneration != scopeRow.uuid(scopeRow.generationID) {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
    }

    private func executeSessionInverse(
        _ group: HistoryPositionPolicy.SessionGroup,
        kind: HistoryDeliveryKind
    ) async -> HistoryResult {
        let effects: [HistoryEffect] = kind == .undo ? Array(group.effects.reversed()) : group.effects
        let commandID = UUID()
        let members = effects.map { effect in
            HistoryMember(
                id: effect.memberID,
                payload: kind == .undo ? effect.undo : effect.redo)
        }
        let command = HistoryCommand(
            id: commandID,
            fingerprint: Data("\(kind.rawValue):\(group.id.uuidString):\(commandID.uuidString)".utf8),
            members: members)
        return await execute(command: command, kind: kind, targetGroup: group.id)
    }

    func inverseMembers(for target: HistoryOperationRecord, kind: HistoryDeliveryKind) throws -> [HistoryMember] {
        let groupID = try target.uuid(target.commandID)
        let actions = try history.records.actions(in: target, ascending: kind == .redo)
        let transactionKey = history.records.transactionKey(groupID)
        guard !actions.isEmpty, Int64(actions.count) == target.memberCount else {
            throw HistoryFailure(.corruptHistory, stage: .admission, disposition: .suspended)
        }
        var identities = Set<UUID>()
        return try actions.enumerated().map { offset, action -> HistoryMember in
            let ordinal = kind == .undo ? actions.count - 1 - offset : offset
            let role: HistoryScopeStorage.CompensationPayloadRole = kind == .undo ? .undo : .redo
            let member = try history.retainedMember(on: action, in: target, transactionKey: transactionKey,
                                                    ordinal: ordinal, role: role)
            guard identities.insert(member.id).inserted else {
                throw HistoryFailure(.corruptHistory, stage: .admission, disposition: .suspended)
            }
            return member
        }
    }

    func executeInverse(target: HistoryOperationRecord, kind: HistoryDeliveryKind) async -> HistoryResult {
        do {
            let groupID = try target.uuid(target.commandID)
            let members = try inverseMembers(for: target, kind: kind)
            guard effectReader?(members) != false else {
                return .failure(HistoryFailure(.compatibility, stage: .admission, disposition: .usable))
            }
            let commandID = UUID()
            let fingerprint = Data("\(kind.rawValue):\(groupID.uuidString):\(commandID.uuidString)".utf8)
            let command = HistoryCommand(id: commandID, fingerprint: fingerprint, members: members)
            return await execute(command: command, kind: kind, targetGroup: groupID)
        } catch {
            suspend()
            return .failure(HistoryFailure(.corruptHistory, stage: .admission, disposition: .suspended,
                                           underlyingDescription: String(describing: error)))
        }
    }

    func execute(
        command: HistoryCommand, kind: HistoryDeliveryKind,
        targetGroup: UUID?
    ) async -> HistoryResult {
        let key = history.records.transactionKey(command.id)
        do {
            // Resolve retries before reserving more storage. Even a full store can recognize
            // an accepted Command, including one whose detailed Actions were pruned.
            if let prior = try history.records.operation(commandID: command.id.uuidString) {
                guard prior.fingerprint == command.fingerprint else {
                    return .failure(HistoryFailure(.identityConflict, stage: .admission, disposition: .usable))
                }
                return await reconcile(prior)
            }
            if let receipt = try history.retiredCommandReceipt(key: key, fingerprint: command.fingerprint) {
                return .accepted(receipt)
            }
            if let failure = admissionFailure(for: command) {
                return .failure(failure)
            }
            let scopeRow = try history.scopeRecord()
            if !scopeRow.recordingEnabled
                && (kind == .command || positionPolicy.sessionGroups.first(where: { $0.id == targetGroup }) == nil) {
                // Reserve the largest bounded inverse pair before delivery: a
                // host effect may be larger than its submitted opaque intent.
                let budget = min(
                    limits.maxStoreBytes / 4,
                    Int64(limits.maxPayloadBytes) * Int64(limits.maxUndoGroups))
                let reserve = Int64(limits.maxPayloadBytes) * 2
                guard reserve <= budget - sessionEffectBytes else {
                    return .failure(HistoryFailure(.capacity, stage: .admission, disposition: .usable))
                }
            }
            let generation = try scopeRow.uuid(scopeRow.generationID)
            let sequence = scopeRow.nextSequence
            let token = HistoryToken(
                scope: scope, generation: generation,
                sequence: sequence, command: command.id)
            let delivery = try prepare(
                command, kind: kind, targetGroup: targetGroup,
                token: token, scopeRow: scopeRow)
            let outcome = await withHostCallback { await host.deliver(delivery) }
            return await finish(commandID: command.id, outcome: outcome)
        } catch let failure as HistoryFailure where failure.cause == .identityConflict {
            return .failure(failure)
        } catch {
            return recoverDeliveryFailure(error, commandID: command.id)
        }
    }

    private func recoverDeliveryFailure(_ error: Error, commandID: UUID) -> HistoryResult {
        context.rollback()
        // Only the stage that survived rollback can establish whether delivery was possible.
        // Cancelling an in-memory preparation after the host has run would lose the evidence
        // needed to reconcile.
        let durableStage = (try? history.records.operation(commandID: commandID.uuidString))?.stage
        if store.writeFailed {
            let stage: HistoryFailureStage =
                durableStage == nil || durableStage == "prepared"
                ? .preparation : .finalization
            return .failure(
                HistoryFailure(
                    .storage, stage: stage, disposition: .suspended,
                    underlyingDescription: String(describing: error)))
        }
        if durableStage == "prepared" {
            do {
                let prepared = try history.records.operation(commandID: commandID.uuidString)
                prepared?.stage = "cancelled"
                prepared?.discardExecutionMaterial()
                try history.saveContext()
                return .failure(
                    HistoryFailure(
                        .storage, stage: .preparation,
                        disposition: .usable,
                        underlyingDescription: String(describing: error)))
            } catch {
                context.rollback()
                suspend()
                return .failure(
                    HistoryFailure(
                        .storage, stage: .preparation,
                        disposition: .suspended,
                        underlyingDescription: String(describing: error)))
            }
        }
        if durableStage == "deliveryStarted" || durableStage == "acceptancePending" {
            suspend()
            return .failure(
                HistoryFailure(
                    .storage, stage: .finalization,
                    disposition: .suspended, underlyingDescription: String(describing: error)
                ))
        }
        return .failure(
            HistoryFailure(
                .storage, stage: .preparation,
                disposition: .usable, underlyingDescription: String(describing: error)))
    }

    private func admissionFailure(for command: HistoryCommand) -> HistoryFailure? {
        guard command.members.count <= limits.maxMembers,
            command.members.allSatisfy({ $0.payload.data.count <= limits.maxPayloadBytes }),
            command.members.reduce(0, { $0 + $1.payload.data.count }) <= limits.maxPayloadBytes
        else {
            return HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        guard history.valid(command) else {
            return HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        guard history.hasCapacity(for: command) else {
            return HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        return nil
    }

    private func prepare(
        _ command: HistoryCommand,
        kind: HistoryDeliveryKind,
        targetGroup: UUID?,
        token: HistoryToken,
        scopeRow: HistoryScopeRecord
    ) throws -> HistoryDelivery {
        let sequence = token.sequence
        let transaction = history.records.insert(HistoryOperationRecord.self)
        transaction.scopeKey = scope.uuidString
        transaction.commandID = command.id.uuidString
        transaction.fingerprint = command.fingerprint
        transaction.generationID = token.generation.uuidString
        transaction.sequence = sequence
        transaction.stage = "prepared"
        transaction.kind = kind.rawValue
        transaction.targetGroupID = targetGroup?.uuidString
        transaction.restorationOrigin = command.restorationOrigin?.uuidString
        transaction.memberCount = Int64(command.members.count)
        transaction.recordedAt = Date()
        transaction.recordsAction = scopeRow.recordingEnabled
        if let presentation = command.presentation {
            history.putPresentation(presentation, on: transaction)
        }
        try history.prepareManifest(command.members, on: transaction)
        scopeRow.nextSequence = sequence + 1
        // These are separate durable fences. A reopened prepared record proves that
        // delivery never began; deliveryStarted requires authoritative host lookup even
        // if the process stopped before the callback actually received the request.
        try history.saveContext()
        transaction.stage = "deliveryStarted"
        try history.saveContext()
        var delivery = HistoryDelivery(
            token: token, kind: kind, members: command.members,
            restorationOrigin: command.restorationOrigin)
        delivery.effectByteLimit = limits.maxPayloadBytes
        return delivery
    }

}
