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
        do {
            if setup.configuration.scopeMode == .existing && !engine.snapshot.isSuspended {
                try engine.transaction.checkAvailableInverses { members in
                    try validateReaders(for: members, setup: setup)
                }
            }
        } catch {
            // A blocked owner retains its lease, but must not hand out a working engine.
            try await engine.close()
            throw error
        }
        return engine
    }

    private func validateReaders(for members: [HistoryMember], setup: HistorySessionSetup) throws {
        if Set(members.map { $0.payload.family }).count > 1 {
            // Mixed operations are opaque to the individual family handlers.
            guard setup.atomicGroupExecutor != nil else { throw failure(.compatibility) }
        } else {
            guard members.allSatisfy({ operations[$0.payload.family]?.acceptsEffect($0.payload) == true })
            else { throw failure(.compatibility) }
        }
    }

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
