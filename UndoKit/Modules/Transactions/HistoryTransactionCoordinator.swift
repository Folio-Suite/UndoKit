// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

enum HistoryHostCallbackContext {
    @TaskLocal static var activeTransactions: Set<ObjectIdentifier> = []
}

/// Native prerequisites participate in the transaction owner's existing FIFO.
@MainActor protocol HistoryAdmissionParticipant: AnyObject {
    func capturePrerequisite() throws -> UUID?
    func settlePrerequisite(
        _ id: UUID,
        execute: @escaping @MainActor (HistoryCommand) async -> HistoryResult
    ) async -> HistoryResult?
    func admissionCompleted(_ result: HistoryResult) async
    func admissionClosing()
    func admissionFailure() -> HistoryFailure?
}

extension HistoryAdmissionParticipant {
    func admissionClosing() {}
    func admissionFailure() -> HistoryFailure? { nil }
}

/// Owns one scope's ordered transaction lifecycle. Only this file mutates the
/// waiting queue and closure state; persistence transitions live alongside it.
@MainActor final class HistoryTransactionCoordinator: HistoryRetainedActivity {
    var snapshotDidChange: (@MainActor (HistorySnapshot) -> Void)?
    var snapshot = HistorySnapshot(
        canUndo: false, canRedo: false,
        isSuspended: false, hasPending: false)
    enum Request {
        case command(HistoryCommand)
        case settle
        case undo(expectedGeneration: UUID?)
        case redo(expectedGeneration: UUID?)
    }

    /// An admitted request can finish before its caller begins waiting.
    @MainActor struct Admission {
        private let wait: @MainActor () async -> HistoryResult

        fileprivate init(wait: @escaping @MainActor () async -> HistoryResult) {
            self.wait = wait
        }

        func result() async -> HistoryResult { await wait() }
    }

    /// A slot is installed before encoding can suspend. Its terminal result is
    /// retained even if cancellation or closure wins before a waiter attaches.
    @MainActor final class Reservation {
        let generation: UUID
        let prerequisite: UUID?
        private let activity: HistoryActivityCompletion
        #if DEBUG
        fileprivate(set) var injectFinalizationFailure = false
        #endif
        fileprivate(set) var request: Request?
        /// Prerequisite work is independent of a dependent request's preparation.
        var executionStarted = false
        fileprivate(set) var terminal: HistoryResult?
        fileprivate var waiters: [CheckedContinuation<HistoryResult, Never>] = []
        fileprivate init(generation: UUID, prerequisite: UUID?, activity: HistoryActivityCompletion) {
            self.generation = generation
            self.prerequisite = prerequisite
            self.activity = activity
        }
        fileprivate func finish(_ result: HistoryResult) {
            guard terminal == nil else { return }
            terminal = result
            activity.finish()
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume(returning: result) }
        }
    }
    weak var participant: (any HistoryAdmissionParticipant)?

    let history: HistoryScopeStorage
    let host: any HistoryHost
    var store: HistoryStore { history.store }
    var scope: UUID { history.scope }
    var limits: HistoryLimits { history.limits }
    var context: NSManagedObjectContext { history.context }
    private var queue: [Reservation] = []
    private var activeReservation: Reservation?
    private var drainActivity: HistoryActivityCompletion?
    let activity: HistoryScopeActivity
    var closing: Bool { activity.closing }
    var closed: Bool { activity.closed }
    var reconciling: Bool { activity.exclusive == .reconciliation }
    var effectReader: (([HistoryMember]) -> Bool)?
    var positionPolicy = HistoryPositionPolicy()
    // Capture the IDs alongside eligibility. Browsing must never re-run a host effect reader.
    var inverseIDs: (undo: UUID?, redo: UUID?) = (nil, nil)
    /// Prepared transactions below this sequence predate this engine session.
    var sessionStartSequence: Int64 = 1
    var sessionEffectBytes: Int64 {
        positionPolicy.sessionGroups.reduce(0) { total, group in
            total
                + group.effects.reduce(0) { bytes, effect in
                    bytes + Int64(effect.undo.data.count + effect.redo.data.count)
                }
        }
    }

    init(history: HistoryScopeStorage, host: any HistoryHost) {
        self.history = history
        self.host = host
        activity = HistoryScopeActivity(store: history.store, scope: history.scope)
    }

    var isExecuting: Bool { drainActivity != nil }
    var isActive: Bool { activity.isActive }
    var hasPending: Bool { isExecuting || !queue.isEmpty }

    private func publishQueueChange() {
        guard snapshot.hasPending != hasPending else { return }
        guard !store.writeFailed, !store.closing, !closing, !closed else {
            updateSnapshot()
            return
        }
        // Position changes publish at finalization. Moving work through the
        // queue alone only changes the pending bit.
        publishSnapshot(canUndo: snapshot.canUndo, canRedo: snapshot.canRedo,
                        isSuspended: snapshot.isSuspended, hasPending: hasPending,
                        generation: snapshot.generation)
    }

    func open(mode: HistoryScopeOpenMode) async throws {
        try await activity.withExclusive(.opening) {
            try history.register(mode: mode)
            sessionStartSequence = try history.scopeRecord().nextSequence
            await reconcileOnOpen()
            try refreshSnapshot()
            try releaseSessionReferences()
        }
    }

    private static func inputFailure(_ error: any Error) -> HistoryFailure {
        error as? HistoryFailure
            ?? HistoryFailure(
                .invalidInput, stage: .admission, disposition: .usable,
                underlyingDescription: String(describing: error))
    }

    private func reserve() -> Result<Reservation, HistoryFailure> {
        guard !HistoryHostCallbackContext.activeTransactions.contains(ObjectIdentifier(self)) else {
            return .failure(HistoryFailure(.busy, stage: .admission, disposition: .usable))
        }
        guard !Task.isCancelled else {
            return .failure(HistoryFailure(.cancelled, stage: .admission, disposition: .usable))
        }
        guard !store.writeFailed, !snapshot.isSuspended else {
            return .failure(
                HistoryFailure(
                    store.writeFailed ? .storage : .unresolved,
                    stage: .admission, disposition: .suspended))
        }
        do { try activity.requireAdmission(exclusive: false, fromCallback: true) } catch let failure as HistoryFailure {
            return .failure(failure)
        } catch { return .failure(HistoryFailure(.busy, stage: .admission, disposition: .usable)) }
        guard let generation = snapshot.generation else {
            return .failure(HistoryFailure(.busy, stage: .admission, disposition: .usable))
        }
        guard queue.count < limits.maxQueueDepth else {
            return .failure(HistoryFailure(.capacity, stage: .admission, disposition: .usable))
        }
        do {
            // Capture the draft and generation now. Another editor can acquire focus while
            // this caller encodes its Command.
            let reservation = Reservation(
                generation: generation,
                prerequisite: try participant?.capturePrerequisite(),
                activity: activity.beginAdmitted())
            queue.append(reservation)
            publishQueueChange()
            return .success(reservation)
        } catch { return .failure(Self.inputFailure(error)) }
    }

    private func complete(_ reservation: Reservation, request: Request) {
        guard reservation.terminal == nil, reservation.request == nil,
            queue.contains(where: { $0 === reservation })
        else { return }
        reservation.request = request
        startDrain()
    }

    private func fail(_ reservation: Reservation, failure: HistoryFailure) {
        if let index = queue.firstIndex(where: { $0 === reservation }) {
            queue.remove(at: index)
        } else {
            // A slot may be active solely to settle an earlier draft. Once its own execution
            // starts, only the transaction outcome can complete the caller.
            guard activeReservation === reservation, !reservation.executionStarted else { return }
        }
        reservation.finish(.failure(failure))
        publishQueueChange()
        startDrain()
    }

    private func result(of reservation: Reservation) async -> HistoryResult {
        await withTaskCancellationHandler {
            if Task.isCancelled { cancelQueued(reservation) }
            if let result = reservation.terminal { return result }
            return await withCheckedContinuation { reservation.waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.cancelQueued(reservation) }
        }
    }

    // An explicit settlement owns the edit. Cancelling a dependent Command
    // leaves the draft it was waiting for independent of that cancellation.
    func checkSettlementCancellation() throws {
        if let slot = activeReservation, case .settle? = slot.request,
            case .failure(let failure)? = slot.terminal {
            throw failure
        }
    }

    private func cancelQueued(_ reservation: Reservation) {
        fail(reservation, failure: HistoryFailure(.cancelled, stage: .admission, disposition: .usable))
    }

    private func startDrain() {
        // Encoding may complete out of order. A later ready slot must wait for the head to
        // supply a request or give up its place.
        guard !isExecuting, queue.first?.request != nil else { return }
        drainActivity = activity.beginAdmitted()
        Task { await drain() }
    }

    private func drain() async {
        while let waiting = queue.first, let request = waiting.request {
            queue.removeFirst()
            activeReservation = waiting
            let result = await executeReserved(request, reservation: waiting)
            // Publication refresh is part of this slot. It cannot change an accepted receipt.
            await withHostCallback { await participant?.admissionCompleted(result) }
            waiting.finish(result)
            activeReservation = nil
            if let failure = participant?.admissionFailure() {
                finishWaiting(
                    HistoryFailure(
                        failure.cause, stage: .admission,
                        disposition: failure.disposition, underlyingDescription: failure.underlyingDescription))
            } else if snapshot.isSuspended || store.writeFailed {
                finishWaiting(
                    HistoryFailure(
                        store.writeFailed ? .storage : .unresolved,
                        stage: .admission, disposition: .suspended))
            }
        }
        // Publishing can synchronously enqueue more work. Release only this drain’s activity
        // after subscribers have seen the new state.
        let completion = drainActivity
        drainActivity = nil
        publishQueueChange()
        completion?.finish()
    }

    private func finishWaiting(_ failure: HistoryFailure) {
        let waiting = queue
        queue.removeAll()
        for slot in waiting { slot.finish(.failure(failure)) }
    }

    func beginClosing(protection: any HistoryRecoveryProtection) {
        protection.invalidateRecoveryPlans()
        guard !closing, !closed else { return }
        activity.beginClosing()
        if let activeReservation, !activeReservation.executionStarted {
            activeReservation.finish(.failure(HistoryFailure(.busy, stage: .admission, disposition: .usable)))
        }
        participant?.admissionClosing()
        finishWaiting(HistoryFailure(.busy, stage: .admission, disposition: .usable))
        updateSnapshot()
    }

    func close(protection: any HistoryRecoveryProtection) async throws {
        try store.activity.requireClosureAdmission(in: store)
        if closed { return }
        beginClosing(protection: protection)
        try await activity.waitUntilIdle()
        do {
            try releaseSessionReferences()
            try history.saveContext()
        } catch {
            publishSnapshot(
                canUndo: false, canRedo: false, isSuspended: true,
                hasPending: false, generation: snapshot.generation)
            throw HistoryFailure(
                .storage, stage: .finalization, disposition: .suspended,
                underlyingDescription: String(describing: error))
        }
        activity.didClose()
        updateSnapshot()
    }
}

extension HistoryTransactionCoordinator {
    /// Install the FIFO slot before capture runs, then encode on the operation's actor.
    func captureAndEnqueue<Captured: Sendable>(
        injectFinalizationFailure: Bool,
        capture: @MainActor () throws -> Captured,
        encode: @escaping @MainActor (Captured, UUID) async throws -> HistoryCommand
    ) async -> HistoryResult {
        let reservation: Reservation
        switch reserve() {
        case .failure(let failure): return .failure(failure)
        case .success(let slot): reservation = slot
        }
        #if DEBUG
        reservation.injectFinalizationFailure = injectFinalizationFailure
        #endif
        do {
            let captured = try capture()
            let encoding = Task { @MainActor in
                guard !Task.isCancelled, reservation.terminal == nil else { return }
                do {
                    let command = try await encode(captured, reservation.generation)
                    self.complete(reservation, request: .command(command))
                } catch {
                    self.fail(reservation, failure: Self.inputFailure(error))
                }
            }
            defer { encoding.cancel() }
            return await result(of: reservation)
        } catch {
            fail(reservation, failure: Self.inputFailure(error))
            return await result(of: reservation)
        }
    }

    /// Specify the request in the caller's actor turn, even if it waits later.
    func admit(_ request: Request) -> Result<Admission, HistoryFailure> {
        reserve().map { reservation in
            complete(reservation, request: request)
            return Admission { await self.result(of: reservation) }
        }
    }

    func enqueue(_ request: Request) async -> HistoryResult {
        switch admit(request) {
        case .failure(let failure): return .failure(failure)
        case .success(let admission): return await admission.result()
        }
    }
}
