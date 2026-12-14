// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

internal import UndoKitDraftJournals

extension HistoryNativeCoordinator {
    func safeguardForClose() async throws {
        closing = true
        // Wake queue work waiting for composition. The closing guard stops it
        // from delivering a draft while the controls and journals are safeguarded.
        resumeComposition()
        if let transaction { try capture(transaction) }
        for state in fields.values {
            if state.proposed != state.base.value || state.composing || state.prepared != nil {
                state.requiresDecision = true
            }
            try persist(state)
        }
        guard !unknown else { throw failure(.hostProtocol, suspended: true) }
    }
    func reopened() {
        closing = false
        refreshAvailability()
    }
    func retireGeneration() throws {
        guard transaction == nil, !unknown, journalOpeningFailure == nil, unboundJournals.isEmpty,
            fields.values.allSatisfy({ $0.prepared == nil && !$0.requiresDecision && $0.proposed == $0.base.value })
        else {
            throw failure(.busy)
        }
        adapters.values.compactMap(\.value).forEach { $0.detach() }
        adapters.removeAll()
        fields.removeAll()
        settled.removeAll()
        guard let configuration = session.configuration, let generation = session.engine?.snapshot.generation else {
            throw failure(.missingHistory)
        }
        inspectJournals(configuration: configuration, generation: generation)
    }
    func historyDidClose() throws {
        guard !unknown else { throw failure(.hostProtocol, suspended: true) }
        if let transaction { retire(transaction) }
        adapters.values.compactMap(\.value).forEach { $0.detach() }
        adapters.removeAll()
        fields.removeAll()
        settled.removeAll()
        journalDirectory = nil
        unboundJournals.removeAll()
        journalOpeningFailure = nil
    }

    func inspectJournals(configuration: HistorySessionConfiguration, generation: UUID) {
        defer { refreshAvailability() }
        journalDirectory = nil
        unboundJournals.removeAll()
        journalOpeningFailure = nil
        do {
            let owner = try DraftJournalDirectory.discover(
                root: configuration.journalDirectory, workingIdentity: configuration.workingIdentity,
                scope: configuration.scope, generation: generation,
                maximumBytes: configuration.limits.maxPayloadBytes * 4)
            journalDirectory = owner
            unboundJournals = owner.fields
        } catch let error as DraftJournalEntryError {
            journalOpeningFailure = describeJournalEntry(error, stage: .admission)
        } catch {
            journalOpeningFailure = HistorySession.describe(error, stage: .admission)
        }
    }

    func readJournal(_ field: String, in directory: DraftJournalDirectory) throws -> HistoryFieldJournal? {
        do { return try directory.read(field: field) } catch let error as DraftJournalEntryError {
            throw describeJournalEntry(error, stage: .preparation)
        }
    }

    private func describeJournalEntry(_ error: DraftJournalEntryError, stage: HistoryFailureStage) -> HistoryFailure {
        switch error {
        case .capacity: HistoryFailure(.capacity, stage: stage, disposition: .suspended)
        case .compatibility: HistoryFailure(.compatibility, stage: stage, disposition: .suspended)
        case .unreadable(let underlying): HistorySession.describe(underlying, stage: .preparation)
        }
    }

    var canRetryLiveRejection: Bool {
        guard !unknown, journalOpeningFailure == nil, issue == nil, unboundJournals.isEmpty, let transaction,
            let state = fields[transaction.field], state.rejected, state.liveRejectionEditable
        else { return false }
        return !fields.values.contains { $0 !== state && $0.requiresDecision }
    }
    func admissionClosing() {
        closing = true
        resumeComposition()
    }
    func admissionFailure() -> HistoryFailure? {
        if let journalOpeningFailure { return journalOpeningFailure }
        if unknown { return failure(.hostProtocol, suspended: true) }
        if let issue { return issue }
        if !unboundJournals.isEmpty || fields.values.contains(where: \.requiresExplicitDecision) {
            return failure(.unresolved, suspended: true)
        }
        return nil
    }
    func restoreTransaction(attachment: UUID, control: UUID, field: String) {
        guard transaction == nil, fields[field]?.requiresDecision == true,
            let adapter = adapters[attachment]?.value
        else { return }
        transaction = Transaction(id: UUID(), attachment: attachment, control: control, field: field, adapter: adapter)
    }
    func liveManager(attachment: UUID, control: UUID?) -> UndoManager? {
        guard let transaction, transaction.attachment == attachment else { return nil }
        if let control, control != transaction.control { return nil }
        return transaction.adapter.liveManager(control: transaction.control)
    }
    func nativeRegistrationObserved() {
        unknown = true
        registrationEpoch &+= 1
        refreshAvailability()
    }
    func prepareExplicitInverse() {
        guard canRetryLiveRejection, !session.snapshot.hasPending, let previous = transaction else { return }
        settled.removeAll()
        transaction = Transaction(
            id: UUID(), attachment: previous.attachment, control: previous.control,
            field: previous.field, adapter: previous.adapter)
    }
    func retryDraft() async -> HistorySubmissionResult {
        if let journalOpeningFailure { return .unexecuted(journalOpeningFailure) }
        guard let engine = session.engine, !engine.transaction.isActive else {
            return .unexecuted(failure(.busy))
        }
        guard !unknown, !closing, !session.snapshot.hasPending else {
            return await session.settleEditing()
        }
        guard let transaction, let state = fields[transaction.field],
            unboundJournals.isEmpty, !fields.values.contains(where: { $0 !== state && $0.requiresDecision })
        else {
            return .unexecuted(failure(.unresolved, suspended: true))
        }
        issue = nil
        settled.removeAll()
        let attempt = UUID()
        self.transaction = Transaction(
            id: attempt, attachment: transaction.attachment, control: transaction.control,
            field: transaction.field, adapter: transaction.adapter)
        // Reservation can fail or be cancelled before settlement ever runs. Only
        // retiring this attempt resolves the decision on a restored draft.
        let requiredDecision = state.requiresDecision
        defer {
            if requiredDecision, self.transaction?.id == attempt {
                state.requiresDecision = true
                refreshAvailability()
            }
        }
        state.composing = false
        state.requiresDecision = false
        state.liveRejectionEditable = false
        if state.rejected {
            state.prepared = nil
            state.rejected = false
        }
        if session.snapshot.isSuspended { _ = await session.reconcile() }
        return await session.settleEditing()
    }
    func discardDraft() async -> HistorySubmissionResult {
        if let journalOpeningFailure { return .unexecuted(journalOpeningFailure) }
        guard !unknown, !closing, unboundJournals.isEmpty
        else { return .unexecuted(failure(.unresolved, suspended: true)) }
        guard session.status.phase == .ready || session.status.phase == .blocked,
            let engine = session.engine
        else { return .unexecuted(failure(.busy)) }
        do { try engine.transaction.requireIdle() } catch {
            return .unexecuted(HistorySession.describe(error, stage: .admission))
        }
        defer { session.refreshStatus() }
        do {
            return try await engine.transaction.withReconciliation {
                session.refreshStatus()
                // Verify every prepared draft before refreshing even one field.
                for state in fields.values where !state.rejected {
                    if let command = state.prepared, try !engine.transaction.cancelledBeforeDelivery(command) {
                        return .unexecuted(failure(.unresolved, suspended: true))
                    }
                }
                return await engine.transaction.withHostCallback { await discardCurrentFields() }
            }
        } catch { return .unexecuted(HistorySession.describe(error, stage: .admission)) }
    }
    private func discardCurrentFields() async -> HistorySubmissionResult {
        do {
            for state in fields.values where state.requiresDecision || state.proposed != state.base.value {
                try await refresh(state)
            }
            if let transaction { retire(transaction) }
            issue = nil
            refreshAvailability()
            return .noChange
        } catch {
            block(error)
            return .unexecuted(issue!)
        }
    }
    func reconcilePresentation() async {
        guard !unknown, journalOpeningFailure == nil, transaction == nil, unboundJournals.isEmpty,
            fields.values.allSatisfy({ $0.prepared == nil && !$0.requiresDecision })
        else { return }
        do {
            for state in fields.values { try await refresh(state) }
            issue = nil
            refreshAvailability()
        } catch { block(error) }
    }
    func reconcileNativeRegistrations() async throws {
        guard session.status.phase != .busy && session.status.phase != .opening && session.status.phase != .closing
        else { throw failure(.busy) }
        let epoch = registrationEpoch
        if let transaction { try capture(transaction) }
        guard epoch == registrationEpoch else { throw failure(.busy) }
        // Explicit host certification authorizes releasing the preserved callback graph.
        // If capture introduced another registration, its evidence needs a separate review.
        clearCertifiedNativeActions()
        unknown = false
        if issue?.cause == .hostProtocol { issue = nil }
        refreshAvailability()
    }
    var nativeCanUndo: Bool { session.status.canUndo }
    var nativeCanRedo: Bool { session.status.canRedo }
    func requestNativeUndo(_ undo: Bool) {
        session.requestNativeOperation(undo ? .undo : .redo)
    }
}
