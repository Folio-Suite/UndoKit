// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    // Only cancellation from durable preparation leaves a cancelled row without
    // a failure. After delivery, closeUsableFailure records the failure in the same save.
    func cancelledBeforeDelivery(_ command: HistoryCommand) throws -> Bool {
        guard !store.writeFailed, let generation = command.expectedGeneration, generation == snapshot.generation,
            let record = try history.records.operation(commandID: command.id.uuidString),
            record.stage == "cancelled", record.kind == HistoryDeliveryKind.command.rawValue,
            record.targetGroupID == nil, record.fingerprint == command.fingerprint,
            record.failureCause == nil, record.failureStage == nil, record.failureDescription == nil
        else { return false }
        let token = try history.token(for: record)
        return token.scope == scope && token.generation == generation && token.command == command.id
    }

    // Recover from the last durable stage. A saved decision can be finalized locally. If
    // delivery may have begun without a saved decision, only the host can say what happened.
    func reconcile(_ transaction: HistoryOperationRecord) async -> HistoryResult {
        switch transaction.stage ?? "" {
        case "accepted":
            do {
                let token = try history.token(for: transaction)
                return .accepted(HistoryReceipt(token: token, groupID: token.command))
            } catch { return .failure(HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)) }
        case "rejected":
            return .rejected
        case "cancelled":
            if let causeName = transaction.failureCause,
                let stageName = transaction.failureStage,
                let cause = HistoryFailureCause(rawValue: causeName),
                let stage = HistoryFailureStage(rawValue: stageName) {
                return .failure(
                    HistoryFailure(
                        cause, stage: stage, disposition: .usable,
                        underlyingDescription: transaction.failureDescription))
            }
            return .failure(HistoryFailure(.busy, stage: .reconciliation, disposition: .usable))
        case "acceptancePending":
            // Finalization verifies the ordered manifest against the staged Actions.
            return finalize(transaction, accepting: true)
        default:
            do {
                // Check before consulting the host. Acceptance rechecks the durable
                // transaction after the suspension, before staging any Actions.
                _ = try history.preparedIDs(transaction)
                return await reconcilePending(transaction)
            } catch {
                suspend()
                return .failure(HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .suspended))
            }
        }
    }

    private func reconcilePending(_ transaction: HistoryOperationRecord) async -> HistoryResult {
        switch transaction.stage {
        // The writer saves deliveryStarted before invoking the host. Failure to save
        // cancellation leaves the preparation visible to the next pending scan.
        case "prepared":
            transaction.stage = "cancelled"
            transaction.discardExecutionMaterial()
            do { try history.saveContext() } catch { context.rollback() }
            return .failure(HistoryFailure(.busy, stage: .reconciliation, disposition: .usable))
        case "rejectionPending":
            return finalize(transaction, accepting: false)
        default:
            return await reconcileDelivered(transaction)
        }
    }

    private func finalize(_ transaction: HistoryOperationRecord, accepting: Bool) -> HistoryResult {
        do {
            if !accepting { return try finalizeRejected(transaction) }
            return try transaction.recordsAction
                ? finalizeAccepted(transaction) : finalizeSessionAccepted(transaction)
        } catch {
            context.rollback()
            suspend()
            return .failure(HistoryFailure(.storage, stage: .finalization, disposition: .suspended))
        }
    }

    private func reconcileDelivered(_ transaction: HistoryOperationRecord) async -> HistoryResult {
        do {
            let token = try history.token(for: transaction)
            let outcome = await withHostCallback { await host.outcome(for: token) }
            return await finish(commandID: token.command, outcome: outcome)
        } catch {
            suspend()
            return .failure(HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended))
        }
    }

    func reconcileOnOpen() async {
        do {
            for row in try history.records.pendingOperations() { _ = await reconcile(row) }
            // Handling a row may itself fail to save. Check the store again before allowing
            // new work, even if every row had a recoverable stage.
            let remaining = try history.records.pendingOperations()
            if remaining.isEmpty { try unsuspend() }
        } catch { suspend() }
    }

    /// Rechecks a suspended transaction against authoritative host evidence.
    /// This never redelivers an operation whose delivery may have started.
    func reconcile(
        completion: (@MainActor (HistoryResult?) async -> Void)? = nil
    ) async -> HistoryResult? {
        if store.writeFailed {
            return .failure(HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended))
        }
        do {
            return try await withReconciliation {
                let result = await reconcileIdle()
                await completion?(result)
                return result
            }
        } catch {
            return .failure(HistoryFailure(
                .busy, stage: .reconciliation, disposition: closing ? .suspended : .usable))
        }
    }

    private func reconcileIdle() async -> HistoryResult? {
        do {
            guard let row = try history.records.pendingOperations().first else {
                try unsuspend()
                if positionPolicy.sessionGroups.isEmpty { try releaseSessionReferences() }
                return nil
            }
            let result = await reconcile(row)
            if case .accepted = result, try history.records.pendingOperations().isEmpty { try unsuspend() }
            if case .rejected = result, try history.records.pendingOperations().isEmpty { try unsuspend() }
            if !snapshot.isSuspended && positionPolicy.sessionGroups.isEmpty { try releaseSessionReferences() }
            return result
        } catch let failure as HistoryFailure {
            return .failure(failure)
        } catch {
            return .failure(HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended))
        }
    }
}
