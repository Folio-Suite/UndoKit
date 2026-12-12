// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryOperationTests: XCTestCase {
    func testRejectedMultiMemberUndoInvalidatesAvailabilityAndPreservesTheWholeGroup() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (command, original) = try await seedGroup(fixture)
        fixture.host.rejectNext = true
        let rejection = await fixture.engine.undo()
        XCTAssertEqual(rejection, .rejected)
        XCTAssertEqual(fixture.host.value, 7)
        XCTAssertEqual(fixture.host.applicationCount, 1)
        XCTAssertEqual(fixture.host.deliveryCount, 2)
        XCTAssertEqual(try fixture.engine.historyPage(limit: 10).map(\.groupID), [original.groupID])
        XCTAssertFalse(fixture.engine.snapshot.canUndo)
        XCTAssertFalse(fixture.engine.snapshot.canRedo)

        let refusal = try XCTUnwrap(fixture.host.receipts.first { !$0.accepted })
        assertInverse(refusal, of: command)
        let before = try Data(contentsOf: fixture.host.url)
        try await fixture.store.close()
        let reopened = try await reopen(fixture)
        let engine = reopened.engine
        XCTAssertEqual(try Data(contentsOf: reopened.host.url), before)
        XCTAssertFalse(engine.snapshot.canUndo)
        XCTAssertFalse(engine.snapshot.canRedo)
        XCTAssertEqual(reopened.host.value, 7)
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.groupID), [original.groupID])

        let unavailable = await engine.undo()
        XCTAssertEqual(unavailable, .noChange)
        XCTAssertEqual(reopened.host.deliveryCount, 2)
        XCTAssertEqual(try Data(contentsOf: reopened.host.url), before)
        try await reopened.store.close()
    }

    func testAcceptedMultiMemberUndoAndRedoKeepIdentitiesAndOrder() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (command, original) = try await seedGroup(fixture)
        let engine = fixture.engine
        let host = fixture.host
        let undo = try receipt(await engine.undo())
        let settledUndo = try XCTUnwrap(host.receipts.first { $0.command == undo.token.command })
        XCTAssertNotEqual(undo.token.command, original.token.command)
        XCTAssertTrue(settledUndo.accepted)
        assertInverse(settledUndo, of: command)
        XCTAssertEqual(host.value, 0)
        XCTAssertEqual(host.applicationCount, 2)
        XCTAssertFalse(engine.snapshot.canUndo)
        XCTAssertTrue(engine.snapshot.canRedo)

        let redo = try receipt(await engine.redo())
        let settledRedo = try XCTUnwrap(host.receipts.first { $0.command == redo.token.command })
        XCTAssertEqual(settledRedo.effects.map(\.member), command.members.map(\.id))
        XCTAssertEqual(settledRedo.effects.map(\.before), [0, 4])
        XCTAssertEqual(settledRedo.effects.map(\.after), [4, 7])
        XCTAssertEqual(host.value, 7)
        XCTAssertEqual(host.applicationCount, 3)
        XCTAssertEqual(host.deliveryCount, 3)
        let history = try engine.historyPage(limit: 10)
        XCTAssertEqual(history.map(\.groupID), [original.groupID, undo.groupID, redo.groupID])
        XCTAssertEqual(history.map(\.kind), [.command, .undo, .redo])
        XCTAssertEqual(history.map(\.memberCount), [2, 2, 2])
        XCTAssertEqual(history[1].sourceGroupID, original.groupID)
        XCTAssertEqual(history[2].sourceGroupID, original.groupID)
        XCTAssertEqual(history[2].compensationGroupID, undo.groupID)
        try await fixture.store.close()
    }

    #if DEBUG
    func testInterruptedMultiMemberUndoReconcilesAcceptedAndRejectedReceiptsOnReopen() async throws {
        let points: [HistoryScopeStorage.FailurePoint] = [
            .acceptanceEvidence, .acceptedFinalization, .rejectionEvidence, .rejectedFinalization,
        ]
        for point in points {
            try await verifyInterruptedUndo(at: point)
        }
    }

    private func verifyInterruptedUndo(at point: HistoryScopeStorage.FailurePoint) async throws {
        let rejected = point == .rejectionEvidence || point == .rejectedFinalization
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (command, original) = try await seedGroup(fixture)
        fixture.host.rejectNext = rejected

        let result = await HistoryScopeStorage.$failSaveAt.withValue(point) {
            await fixture.engine.undo()
        }
        guard case .failure(let failure) = result else {
            XCTFail("Injected interruption did not report failure at \(point)")
            try await fixture.store.close()
            return
        }
        XCTAssertEqual(failure.cause, .storage, "\(point)")
        XCTAssertEqual(failure.stage, .finalization, "\(point)")
        XCTAssertEqual(failure.disposition, .suspended, "\(point)")
        XCTAssertTrue(fixture.engine.snapshot.isSuspended, "\(point)")
        XCTAssertEqual(try fixture.store.inspectScope(fixture.scope).pendingRecoveryCount, 1, "\(point)")
        XCTAssertEqual(try fixture.engine.historyPage(limit: 10).map(\.groupID), [original.groupID], "\(point)")

        let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let inverse = try XCTUnwrap(host.receipts.first { $0.command != command.id })
        assertInverse(inverse, of: command)
        XCTAssertEqual(inverse.accepted, !rejected, "\(point)")
        XCTAssertEqual(host.value, rejected ? 7 : 0, "\(point)")
        XCTAssertEqual(host.applicationCount, rejected ? 1 : 2, "\(point)")
        XCTAssertEqual(host.deliveryCount, 2, "\(point)")
        let hostBytes = try Data(contentsOf: host.url)
        try await fixture.store.close()

        let reopened = try await reopen(fixture)
        let engine = reopened.engine
        XCTAssertFalse(engine.snapshot.isSuspended, "\(point)")
        XCTAssertEqual(try reopened.store.inspectScope(fixture.scope).pendingRecoveryCount, 0, "\(point)")
        XCTAssertFalse(engine.snapshot.canUndo, "\(point)")
        XCTAssertEqual(engine.snapshot.canRedo, !rejected, "\(point)")
        XCTAssertEqual(reopened.host.value, rejected ? 7 : 0, "\(point)")
        XCTAssertEqual(reopened.host.deliveryCount, 2, "\(point)")
        XCTAssertEqual(try Data(contentsOf: reopened.host.url), hostBytes, "\(point)")
        let history = try engine.historyPage(limit: 10)
        if rejected {
            XCTAssertEqual(history.map(\.groupID), [original.groupID], "\(point)")
        } else {
            XCTAssertEqual(history.map(\.groupID), [original.groupID, inverse.command], "\(point)")
            XCTAssertEqual(history.map(\.kind), [.command, .undo], "\(point)")
            XCTAssertEqual(history.map(\.memberCount), [2, 2], "\(point)")
            XCTAssertEqual(history.last?.sourceGroupID, original.groupID, "\(point)")
        }
        try await reopened.store.close()
    }
    #endif

    func testPrunedReceiptsStillRequireExactEarlierIdentityWithUnchangedTip() async throws {
        let fixture = try await makeFixture(limits: HistoryLimits(maxUndoGroups: 1))
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let earlier = command(4)
        let retired = try receipt(await fixture.engine.submit(earlier))
        let refused = command(6)
        fixture.host.rejectNext = true
        let rejection = await fixture.engine.submit(refused)
        XCTAssertEqual(rejection, .rejected)
        let second = try receipt(await fixture.engine.submit(command(7)))
        let tip = try receipt(await fixture.engine.submit(command(11)))
        let boundary = try fixture.engine.createCheckpoint(name: "Eleven", state: PersistenceEvidenceHost.payload(11))
        let pruned = try fixture.engine.consolidateHistory(through: boundary.id,
            policy: HistoryRetentionPolicy(targetDetailedGroups: 0))
        XCTAssertEqual(pruned.removedGroups, 2)
        XCTAssertEqual(try fixture.engine.historyPage(limit: 10).map(\.groupID), [tip.groupID])
        try await fixture.store.close()

        let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let accepted = Set(host.receipts.filter(\.accepted).map(token))
        XCTAssertEqual(accepted, [retired.token, second.token, tip.token])
        XCTAssertEqual(host.value, 11)
        let rejectedReceipt = try XCTUnwrap(host.receipts.first { $0.command == refused.id })
        let retiredImpostor = HistoryToken(scope: retired.token.scope, generation: retired.token.generation,
            sequence: retired.token.sequence, command: UUID())
        let missing = accepted.subtracting([retired.token])
        let replaced = missing.union([retiredImpostor])
        XCTAssertEqual(replaced.count, accepted.count)
        XCTAssertEqual(replaced.map(\.sequence).sorted(), accepted.map(\.sequence).sorted())

        let before = try storeBytes(fixture.store.url)
        let hostBefore = try Data(contentsOf: host.url)
        let configuration = HistorySessionConfiguration(historyURL: fixture.store.url, scope: fixture.scope,
            workingIdentity: fixture.identity, mode: .existing, limits: fixture.limits)
        let operation = try sessionTestOperation(SessionTestHost())
        let owners = HistorySessions()
        for incorrect in [missing, replaced, accepted.union([token(rejectedReceipt)])] {
            XCTAssertTrue(incorrect.contains(tip.token))
            let session = await open(owners, configuration: configuration, receipts: incorrect,
                                     operation: operation.erased)
            XCTAssertEqual(session.status.phase, .blocked)
            XCTAssertEqual(session.status.issue?.cause, .identityConflict)
            XCTAssertEqual(session.status.issue?.stage, .admission)
            XCTAssertEqual(session.status.issue?.disposition, .suspended)
            await session.close()
            XCTAssertEqual(try storeBytes(fixture.store.url), before)
            XCTAssertEqual(try Data(contentsOf: host.url), hostBefore)
        }

        let session = await open(owners, configuration: configuration, receipts: accepted, operation: operation.erased)
        // Exact receipts pass pairing, but this unrelated typed reader cannot decode the opaque counter.
        XCTAssertEqual(session.status.issue?.cause, .compatibility)
        await session.close()
        try await verifyRetries(in: fixture, earlier: earlier, expected: retired, refused: refused, tip: tip.groupID)
    }
}

private extension HistoryOperationTests {
    func verifyRetries(in fixture: Fixture, earlier: HistoryCommand, expected: HistoryReceipt,
                       refused: HistoryCommand, tip: UUID) async throws {
        let before = try Data(contentsOf: fixture.host.url)
        let original = try await reopen(fixture)
        let engine = original.engine
        XCTAssertTrue(engine.snapshot.canUndo)
        XCTAssertFalse(engine.snapshot.canRedo)
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.groupID), [tip])
        let replay = await engine.submit(earlier)
        guard case .accepted(let retried) = replay else {
            XCTFail("Pruned accepted Command did not replay its exact receipt")
            return
        }
        XCTAssertEqual(retried, expected)
        let retryOfRefusal = await engine.submit(refused)
        XCTAssertEqual(retryOfRefusal, .rejected)
        XCTAssertEqual(try engine.historyPage(limit: 10).map(\.groupID), [tip])
        try await original.store.close()
        XCTAssertEqual(try Data(contentsOf: fixture.host.url), before)
    }

    struct Fixture {
        let directory: URL
        let identity: UUID
        let scope: UUID
        let resource: HistoryObjectReference
        let limits: HistoryLimits
        let store: HistoryStore
        let engine: HistoryEngine
        let host: PersistenceEvidenceHost
    }

    func makeFixture(limits: HistoryLimits = HistoryLimits()) async throws -> Fixture {
        let directory = try testDirectory()
        let resource = HistoryObjectReference(storeID: UUID(), objectKey: "counter-semantics", versionKey: "v1")
        let host = try PersistenceEvidenceHost(directory: directory, resource: resource)
        try Data("Counter semantics v1".utf8).write(to: host.resourceURL)
        let identity = UUID()
        let scope = UUID()
        let url = directory.appendingPathComponent("History.sqlite")
        let store = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create, limits: limits)
        let engine = try await store.openScope(scope, mode: .create, host: host)
        return Fixture(directory: directory, identity: identity, scope: scope, resource: resource,
                       limits: limits, store: store, engine: engine, host: host)
    }

    func reopen(_ fixture: Fixture) async throws -> Fixture {
        let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
        let store = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity,
                                                mode: .existing, limits: fixture.limits)
        let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
        return Fixture(directory: fixture.directory, identity: fixture.identity, scope: fixture.scope,
                       resource: fixture.resource, limits: fixture.limits, store: store, engine: engine, host: host)
    }

    func seedGroup(_ fixture: Fixture) async throws -> (HistoryCommand, HistoryReceipt) {
        let command = HistoryCommand(fingerprint: Data("set four then seven".utf8), members: [
            HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
            HistoryMember(payload: PersistenceEvidenceHost.payload(7)),
        ])
        let accepted = try receipt(await fixture.engine.submit(command))
        XCTAssertEqual(fixture.host.value, 7)
        XCTAssertEqual(fixture.host.applicationCount, 1)
        XCTAssertEqual(fixture.host.deliveryCount, 1)
        return (command, accepted)
    }

    func assertInverse(_ inverse: PersistenceEvidenceHost.Receipt, of command: HistoryCommand,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(inverse.effects.map(\.member), command.members.reversed().map(\.id), file: file, line: line)
        XCTAssertEqual(inverse.effects.map(\.before), [7, 4], file: file, line: line)
        XCTAssertEqual(inverse.effects.map(\.after), [4, 0], file: file, line: line)
    }

    func command(_ value: Int) -> HistoryCommand {
        HistoryCommand(fingerprint: Data("set \(value)".utf8), payload: PersistenceEvidenceHost.payload(value))
    }

    enum ControlFailure: Error {
        case expectedAcceptance(HistoryResult)
    }

    func receipt(_ result: HistoryResult) throws -> HistoryReceipt {
        guard case .accepted(let receipt) = result else { throw ControlFailure.expectedAcceptance(result) }
        return receipt
    }

    func token(_ receipt: PersistenceEvidenceHost.Receipt) -> HistoryToken {
        HistoryToken(scope: receipt.scope, generation: receipt.generation, sequence: receipt.sequence,
                     command: receipt.command)
    }

    func open(_ owners: HistorySessions, configuration: HistorySessionConfiguration,
              receipts: Set<HistoryToken>, operation: AnyHistoryOperation) async -> HistorySession {
        await owners.open(documentURL: configuration.historyURL, mode: .existing, lease: SessionTestLease()) {
            HistorySessionSetup(configuration: configuration, operations: [operation],
                                acceptedTokens: { _ in receipts })
        }
    }

    func storeBytes(_ url: URL) throws -> [String: Data] {
        var contents: [String: Data] = [:]
        for suffix in ["", "-wal", "-shm", "-journal", ".owner"] {
            let path = url.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                contents[suffix] = try Data(contentsOf: URL(fileURLWithPath: path))
            }
        }
        return contents
    }
}
