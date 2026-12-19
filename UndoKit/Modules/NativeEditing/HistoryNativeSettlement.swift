// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistoryNativeCoordinator {
    func capturePrerequisite() throws -> UUID? {
        // Every ordinary reservation passes here. Host reconciliation stays available.
        if let journalOpeningFailure { throw journalOpeningFailure }
        if let openingFailure = session.issue { throw openingFailure }
        guard !unknown, issue == nil else { throw issue ?? failure(.hostProtocol, suspended: true) }
        if !unboundJournals.isEmpty || fields.values.contains(where: \.requiresExplicitDecision) {
            throw failure(.unresolved, suspended: true)
        }
        guard let transaction else { return nil }
        // Snapshot the draft at reservation time before asynchronous Command encoding.
        try capture(transaction)
        return transaction.id
    }
    func settlePrerequisite(_ id: UUID, execute: @escaping @MainActor (HistoryCommand) async -> HistoryResult) async
        -> HistoryResult? {
        // Several reserved requests may share one prerequisite. They must see the
        // same accepted, rejected, or failed result for that captured transaction.
        if let result = settled[id] { return result }
        guard let current = transaction, current.id == id, let state = fields[current.field] else { return nil }
        // Captured composition can finish on the main actor while the FIFO waits.
        // Closure also wakes this waiter and prevents delivery below.
        if state.composing { await withCheckedContinuation { compositionWaiters.append($0) } }
        guard !closing, !unknown, let currentTransaction = transaction, currentTransaction.id == id else {
            return .failure(failure(.cancelled))
        }
        do {
            try capture(currentTransaction)
            guard !state.composing else { return .failure(failure(.busy)) }
            try await prepareSettlement(state)
            guard let command = state.prepared else {
                try await state.refresh(in: self)
                retire(currentTransaction)
                return nil
            }
            // Put the exact Command in the field journal before entering durable delivery.
            try state.persist()
            let result = await execute(command)
            try await completeSettlement(result, transaction: currentTransaction, state: state)
            refreshAvailability()
            return result
        } catch {
            if state.prepared != nil { state.requiresDecision = true }
            block(error)
            return .failure(issue!)
        }
    }
    private func prepareSettlement(_ state: any NativeDraft) async throws {
        if state.rejected {
            // A proved rejection permits a new Command if the original base still holds.
            state.prepared = nil
            state.rejected = false
            state.liveRejectionEditable = false
            state.requiresDecision = false
            refreshAvailability()
        }
        if let command = state.prepared {
            // A restored draft only reaches settlement after explicit Retry. Keep
            // the old evidence until a fresh Command passes the original base check.
            guard let engine = session.engine,
                try engine.transaction.cancelledBeforeDelivery(command)
            else { return }
        }
        // The snapshot comparison includes the opaque revision. Equal text alone
        // cannot authorize rebasing captured intent onto a newer domain state.
        try await state.verifyBase()
        guard let engine = session.engine, let generation = engine.snapshot.generation else {
            throw failure(.missingHistory)
        }
        let prepared = try await state.prepare(generation: generation)
        // A cancelled caller cannot replace the recoverable evidence with a
        // fresh identity that will never enter transaction preparation.
        try engine.transaction.checkSettlementCancellation()
        state.prepared = prepared
    }
    private func completeSettlement(
        _ result: HistoryResult, transaction: Transaction, state: any NativeDraft
    ) async throws {
        settled[transaction.id] = result
        switch result {
        case .accepted, .noChange:
            // Publication can fail after acceptance. Keep the submission result and
            // report the refresh problem separately through the session’s issue.
            do {
                try await state.refresh(in: self)
                retire(transaction)
                // The draft is already durable even if a dependent Command later fails.
                if case .accepted(let receipt) = result {
                    try await refreshEligibleFields(for: receipt, excluding: state)
                }
            } catch { block(error) }
        case .rejected:
            state.rejected = true
            state.liveRejectionEditable =
                self.transaction?.id == transaction.id
                && adapters[transaction.attachment]?.value === transaction.adapter
            state.requiresDecision = true
            try state.persist()
        case .failure:
            state.liveRejectionEditable = false
            state.requiresDecision = true
            try state.persist()
        }
    }
    private func refreshEligibleFields(
        for receipt: HistoryReceipt, excluding active: (any NativeDraft)? = nil
    ) async throws {
        for state in fields.values where state !== active && state.prepared == nil && !state.requiresDecision {
            // Reconciliation and retry can return the same accepted Command.
            guard state.lastPublishedToken != receipt.token else { continue }
            try await state.refresh(in: self)
            state.lastPublishedToken = receipt.token
        }
    }

    func didAcceptChange(_ receipt: HistoryReceipt) async {
        do { try await refreshEligibleFields(for: receipt) } catch { block(error) }
        refreshAvailability()
    }
}
