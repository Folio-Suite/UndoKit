// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Retained before asynchronous store acquisition, including failed partial session setup.
@MainActor final class HistorySessionStoreOwner {
    let configuration: HistorySessionConfiguration
    var scopes: Set<UUID> = []
    private struct WeakSession { weak var value: HistorySession? }
    private var sessions: [UUID: WeakSession] = [:]
    private(set) var store: HistoryStore?
    private var acquisition: Task<HistoryStore, Error>?
    init(configuration: HistorySessionConfiguration) { self.configuration = configuration }
    func register(_ session: HistorySession, scope: UUID) {
        scopes.insert(scope)
        sessions[scope] = WeakSession(value: session)
    }
    func requireNativeIdle() throws {
        // Maintenance touches the physical store and must account for native
        // draft state in every attached scope, including work outside the engine.
        for registration in sessions.values {
            // An idle check must not capture a live control or write its journal.
            guard let session = registration.value, !session.status.isEditingBlocked,
                session.nativeCoordinator.transaction == nil,
                try session.nativeCoordinator.capturePrerequisite() == nil
            else {
                throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
            }
        }
    }
    func release(scope: UUID) async throws {
        guard scopes.contains(scope) else { return }
        // Keep the last registration until close succeeds so ownership remains
        // available for retry if saving or releasing the store fails.
        if scopes.count == 1 { try await store?.close() }
        scopes.remove(scope)
        sessions.removeValue(forKey: scope)
    }
    func acquire(for setup: HistorySessionSetup) async throws -> HistoryStore {
        func validate(_ store: HistoryStore) throws {
            if case .existing = setup.configuration.scopeMode, let receipts = setup.acceptedTokens {
                try store.validateHostReceipts(for: setup.configuration.scope, acceptedTokens: receipts)
            }
        }
        // A failed receipt check belongs to the scope that requested it. Other
        // scopes can still acquire the physical store with their own evidence.
        while let acquisition { _ = await acquisition.result }
        if let store {
            try validate(store)
            return store
        }
        let task = Task { @MainActor in
            defer { acquisition = nil }
            let opening = HistoryStore.Opening(workingIdentity: configuration.workingIdentity,
                                               mode: setup.configuration.mode, limits: configuration.limits)
            let acquired = try await HistoryStore.open(at: configuration.historyURL, opening: opening,
                                                       access: .readWrite, validateInspection: validate)
            store = acquired
            return acquired
        }
        acquisition = task
        return try await task.value
    }
}
