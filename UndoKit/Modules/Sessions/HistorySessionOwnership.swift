// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistorySession {
    func open(
        mode: HistoryOpenMode,
        configure: @MainActor () async throws -> HistorySessionSetup
    ) async {
        defer {
            opening = false
            refreshStatus()
            let waiters = openingWaiters
            openingWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        do {
            // Opening and closing share the callback fence. A callback that
            // awaited this session's closure would wait on its own return.
            let callbacks = HistorySessionCallbackContext.active.union([ObjectIdentifier(self)])
            let setup = try await HistorySessionCallbackContext.$active.withValue(callbacks) {
                leaseAcquisitionStarted = true
                try await lease.open(mode)
                return try await configure()
            }
            guard setup.configuration.mode == mode else { throw failure(.invalidInput) }
            configuration = setup.configuration
            var registered: [String: AnyHistoryOperation] = [:]
            for operation in setup.operations {
                guard registered[operation.operation] == nil else { throw failure(.identityConflict) }
                registered[operation.operation] = operation
            }
            guard !registered.isEmpty, let collection else { throw failure(.invalidInput) }
            operations = registered
            try collection.register(setup: setup, session: self)
            let host = try HistoryHostRegistry(
                registrations: registered.values.map { ($0.operation, $0.host) },
                atomicGroupExecutor: setup.atomicGroupExecutor, atomicOutcomeLookup: setup.atomicOutcomeLookup)
            let owner = try collection.storeOwner(for: setup.configuration, session: self)
            storeOwner = owner
            let store = try await owner.acquire(for: setup)
            let engine = try await openEngine(in: store, setup: setup, host: host)
            self.engine = engine
            engine.transaction.participant = nativeCoordinator
            guard let generation = engine.snapshot.generation else { throw failure(.missingHistory) }
            try nativeCoordinator.inspectJournals(configuration: setup.configuration, generation: generation)
            nativeCoordinator.reopened()
            engine.snapshotDidChange = { [weak self, weak engine] _ in
                guard let self, let engine, self.engine === engine else { return }
                self.refreshStatus()
            }
        } catch { issue = Self.describe(error, stage: .admission) }
    }

    private func openEngine(
        in store: HistoryStore, setup: HistorySessionSetup, host: HistoryHostRegistry
    ) async throws -> HistoryEngine {
        let engine = try await store.openScope(
            setup.configuration.scope, mode: setup.configuration.scopeMode, host: host)
        let reader = HistoryFamilyRouter.effectReader(
            operations: operations, supportsMixed: setup.atomicGroupExecutor != nil)
        engine.transaction.effectReader = reader
        do {
            // Check eligible inverses before advertising ordinary availability.
            // A suspended engine must resolve its prior outcome first.
            if setup.configuration.scopeMode == .existing && !engine.snapshot.isSuspended {
                try engine.transaction.checkAvailableInverses { members in
                    guard reader(members) else { throw failure(.compatibility) }
                }
            }
        } catch {
            // Close the unusable engine before publishing the blocked session,
            // which retains its lease and store for orderly closure.
            try await engine.close()
            throw error
        }
        return engine
    }

    /// Attempts to finish this session and release its host lease.
    ///
    /// Closing stops new admission, safeguards native drafts, and waits for
    /// active history work to reach a recoverable state. Waiting requests that
    /// never began return as unexecuted. Unresolved work can survive a successful
    /// close when its recovery evidence is durable.
    ///
    /// Call from the application lifecycle after lease or configuration callbacks
    /// and affected history host or store callbacks have returned. A call from
    /// one of those callbacks returns immediately to avoid waiting on itself.
    /// Concurrent callers wait for the in-progress closure attempt.
    ///
    /// Confirm ``HistorySessionPhase/closed`` in ``HistorySession/status`` after
    /// awaiting this method. A failure leaves the session retained with an issue.
    /// The host lease may already have closed if native callbacks arrived during
    /// teardown. Address the issue on the retained session before retrying closure.
    public func close() async {
        if closed { return }
        guard !HistorySessionCallbackContext.active.contains(ObjectIdentifier(self)),
            engine.map({
                !HistoryHostCallbackContext.activeTransactions.contains(ObjectIdentifier($0.transaction))
                    && !HistoryStore.deliveringStores.contains(ObjectIdentifier($0.store))
            }) ?? true
        else { return }
        closeRequested = true
        refreshStatus()
        // An opening task can still own an in-flight lease or store operation.
        // Keep close requested across the wait so opening cannot restore readiness.
        if opening { await withCheckedContinuation { openingWaiters.append($0) } }
        if closing {
            await withCheckedContinuation { closingWaiters.append($0) }
            return
        }
        closing = true
        defer {
            closing = false
            let waiters = closingWaiters
            closingWaiters.removeAll()
            waiters.forEach { $0.resume() }
            refreshStatus()
        }
        do {
            try await nativeCoordinator.safeguardForClose()
            try await engine?.close()
            if let owner = storeOwner {
                if let collection {
                    try await collection.release(owner, session: self)
                } else if let scope = configuration?.scope {
                    try await owner.release(scope: scope)
                }
            }
            try nativeCoordinator.historyDidClose()
            if leaseAcquisitionStarted {
                let callbacks = HistorySessionCallbackContext.active.union([ObjectIdentifier(self)])
                try await HistorySessionCallbackContext.$active.withValue(callbacks) { try await lease.close() }
                leaseAcquisitionStarted = false
            }
            // Recheck native safety after the lease callback's suspension. A
            // registration can arrive while asynchronous teardown is in flight.
            try await nativeCoordinator.safeguardForClose()
            engine = nil
            storeOwner = nil
            closed = true
            issue = nil
            epoch = UUID()
        } catch { issue = Self.describe(error, stage: .finalization) }
    }

    func waitForOpening() async {
        guard !HistorySessionCallbackContext.active.contains(ObjectIdentifier(self)) else { return }
        if opening { await withCheckedContinuation { openingWaiters.append($0) } }
    }
}
