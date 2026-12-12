// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if DEBUG
import Foundation
@testable import UndoKit
import XCTest

/// A paired host can enumerate receipt identities even while its effect lookup is unavailable.
@MainActor private final class IdentitiesOnlyHost: HistoryHost {
    let base: PersistenceEvidenceHost
    var deliveries = 0
    var lookups = 0

    init(_ base: PersistenceEvidenceHost) {
        self.base = base
    }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        return await base.deliver(delivery)
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        lookups += 1
        return .unresolved
    }

    func tokens(for generation: UUID) throws -> Set<HistoryToken> {
        Set(base.receipts.filter { $0.accepted && $0.generation == generation }.map {
            HistoryToken(scope: $0.scope, generation: $0.generation, sequence: $0.sequence, command: $0.command)
        })
    }
}

extension HistoryPersistenceFailureTests {
    // The saved effects and the host’s receipt identities suffice even when the host cannot return the effects again.
    func testStagedObservedGroupRecoversWithIdentitiesOnlyAndSurvivesForeignPruning() async throws {
        let limits = HistoryLimits(maxUndoGroups: 1)
        let fixture = try await makeFixture(limits: limits)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let command = stagedTwoMemberCommand()
        let result = await HistoryScopeStorage.$failSaveAt.withValue(.acceptedFinalization) {
            await fixture.engine.submit(command)
        }
        assertStorageFailure(result, stage: .finalization)
        XCTAssertFalse(fixture.engine.snapshot.canUndo)
        XCTAssertTrue(try fixture.engine.historyPage(limit: 10).isEmpty)
        let savedBytes = try Data(contentsOf: fixture.host.url)
        try await fixture.store.close()

        let store = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity,
                                                 mode: .existing, limits: limits)
        XCTAssertEqual(try store.inspectScope(fixture.scope).pendingRecoveryCount, 1)
        XCTAssertTrue(try store.historyPage(scope: fixture.scope, limit: 10).isEmpty)
        XCTAssertEqual(try store.requiredObjects(in: fixture.resource.storeID, limit: 10)
            .objects.map(\.referenceCount), [2])
        try await assertCleanupRefused(in: store, retentionStore: fixture.resource.storeID)

        try await pruneForeignScope(in: store, directory: fixture.directory)
        XCTAssertTrue(try store.historyPage(scope: fixture.scope, limit: 10).isEmpty)
        XCTAssertEqual(try store.requiredObjects(in: fixture.resource.storeID, limit: 10)
            .objects.map(\.referenceCount), [2])

        let fresh = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let host = IdentitiesOnlyHost(fresh)
        try store.validateHostReceipts(for: fixture.scope, acceptedTokens: host.tokens)
        let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.groupID), [command.id])
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.memberCount), [2])
        guard case .accepted(let replay) = await engine.submit(command) else {
            XCTFail("Lost exact retry")
            return
        }
        XCTAssertEqual(replay.token, try XCTUnwrap(host.tokens(for: replay.token.generation).first))
        XCTAssertEqual(replay.groupID, command.id)
        XCTAssertEqual(host.lookups, 0)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(fresh.deliveryCount, 1)
        XCTAssertEqual(try Data(contentsOf: fresh.url), savedBytes)
        try await assertRecoveredInverses(engine, host: host, command: command)
        try await store.close()
    }

    private func pruneForeignScope(in store: HistoryStore, directory: URL) async throws {
        let otherURL = directory.appendingPathComponent("other-scope.json")
        let otherHost = try CounterHost(url: otherURL)
        let other = try await store.openScope(UUID(), mode: .create, host: otherHost)
        for value in 1...3 {
            let request = HistoryCommand(fingerprint: Data([UInt8(value)]), payload: payload(value))
            guard case .accepted = await other.submit(request) else {
                XCTFail("Foreign scope edit failed")
                return
            }
        }
        let tip = try other.createCheckpoint(name: "Three", state: payload(3))
        let pruned = try other.consolidateHistory(
            through: tip.id, policy: HistoryRetentionPolicy(targetDetailedGroups: 0))
        XCTAssertEqual(pruned.removedGroups, 2)
    }

    private func assertRecoveredInverses(
        _ engine: HistoryEngine, host: IdentitiesOnlyHost, command: HistoryCommand
    ) async throws {
        guard case .accepted(let inverse) = await engine.undo() else {
            XCTFail("Recovered Undo failed")
            return
        }
        let undone = try XCTUnwrap(host.base.receipts.first { $0.command == inverse.token.command })
        XCTAssertEqual(undone.effects.map(\.member), command.members.reversed().map(\.id))
        XCTAssertEqual(undone.effects.map(\.after), [4, 0])
        guard case .accepted(let forward) = await engine.redo() else {
            XCTFail("Recovered Redo failed")
            return
        }
        let redone = try XCTUnwrap(host.base.receipts.first { $0.command == forward.token.command })
        XCTAssertEqual(redone.effects.map(\.member), command.members.map(\.id))
        XCTAssertEqual(redone.effects.map(\.after), [4, 7])
        XCTAssertEqual(host.base.deliveryCount, 3)
        XCTAssertEqual(host.lookups, 0)
    }

    // Without staged acceptance, an identity alone cannot reconstruct the effects needed for Undo.
    func testStagedMissingAcceptanceEvidenceWaitsForFullHostOutcome() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let command = stagedTwoMemberCommand()
        let failed = await HistoryScopeStorage.$failSaveAt.withValue(.acceptanceEvidence) {
            await fixture.engine.submit(command)
        }
        assertStorageFailure(failed, stage: .finalization)
        try await fixture.store.close()
        let store = try await HistoryStore.open(
            at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
        let base = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let host = IdentitiesOnlyHost(base)
        try store.validateHostReceipts(for: fixture.scope, acceptedTokens: host.tokens)
        let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
        XCTAssertTrue(engine.snapshot.isSuspended)
        XCTAssertTrue(try engine.historyPage(limit: 1).isEmpty)
        XCTAssertGreaterThan(host.lookups, 0)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(host.base.value, 7)
        XCTAssertEqual(try store.inspectScope(fixture.scope).pendingRecoveryCount, 1)
        try await store.close()
    }

    func testStagedRecordingOffKeepsTheReceiptWithoutDurableActions() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try fixture.engine.setRecording(.off)
        let command = stagedTwoMemberCommand()
        guard case .accepted = await fixture.engine.submit(command) else {
            XCTFail("Recording-off edit failed")
            return
        }
        XCTAssertTrue(fixture.engine.snapshot.canUndo)
        XCTAssertTrue(try fixture.engine.historyPage(limit: 1).isEmpty)
        XCTAssertTrue(try fixture.store.context.fetch(HistoryActionRecord.fetchRequest()).isEmpty)
        let operations = try fixture.store.context.fetch(HistoryOperationRecord.fetchRequest())
        XCTAssertTrue(operations.allSatisfy { $0.preparedManifest == nil })
        try await fixture.store.close()
        let store = try await HistoryStore.open(
            at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
        let base = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let host = IdentitiesOnlyHost(base)
        try store.validateHostReceipts(for: fixture.scope, acceptedTokens: host.tokens)
        let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertFalse(engine.snapshot.canUndo)
        XCTAssertFalse(engine.snapshot.canRedo)
        XCTAssertTrue(try engine.historyPage(limit: 1).isEmpty)
        guard case .accepted(let replay) = await engine.submit(command) else {
            XCTFail("Recording-off retry failed")
            return
        }
        XCTAssertEqual(replay.token, try XCTUnwrap(host.tokens(for: replay.token.generation).first))
        XCTAssertEqual(host.lookups, 0)
        XCTAssertEqual(host.deliveries, 0)
        XCTAssertEqual(host.base.value, 7)
        try await store.close()
    }

    func stagedTwoMemberCommand() -> HistoryCommand {
        HistoryCommand(fingerprint: Data("staged 4 then 7".utf8), members: [
            HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
            HistoryMember(payload: PersistenceEvidenceHost.payload(7)),
        ])
    }
}
#endif
