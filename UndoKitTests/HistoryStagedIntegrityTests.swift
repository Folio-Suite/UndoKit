// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

extension HistoryPersistenceFailureTests {
    func testStagedRejectedAndUnresolvedCommandsDoNotPublishEffects() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.host.rejectNext = true
        let declined = HistoryCommand(fingerprint: Data([11]), payload: PersistenceEvidenceHost.payload(11))
        let rejection = await fixture.engine.submit(declined)
        XCTAssertEqual(rejection, .rejected)
        XCTAssertTrue(try fixture.store.context.fetch(HistoryActionRecord.fetchRequest()).isEmpty)
        fixture.host.hideOutcome = true
        let uncertain = HistoryCommand(fingerprint: Data([12]), payload: PersistenceEvidenceHost.payload(12))
        let pending = await fixture.engine.submit(uncertain)
        guard case .failure(let failure) = pending else {
            XCTFail("Missing unresolved outcome")
            return
        }
        XCTAssertEqual(failure.disposition, .suspended)
        XCTAssertTrue(try fixture.store.context.fetch(HistoryActionRecord.fetchRequest()).isEmpty)
        XCTAssertTrue(try fixture.engine.historyPage(limit: 1).isEmpty)
        XCTAssertThrowsError(try fixture.engine.beginRecoveryPlan(to: .group(uncertain.id), using: .acceptedEffects))
        fixture.host.hideOutcome = false
        guard case .accepted = await fixture.engine.reconcile() else {
            XCTFail("Did not reconcile the receipt")
            return
        }
        XCTAssertEqual(try fixture.engine.historyPage(limit: 2).map(\.groupID), [uncertain.id])
        XCTAssertEqual(try fixture.store.context.fetch(HistoryActionRecord.fetchRequest()).count, 1)
        XCTAssertEqual(fixture.host.deliveryCount, 2)
        try await fixture.store.close()
    }

    #if DEBUG
    func testStagedDamagedGroupRemainsPendingAcrossRepeatedReconciliation() async throws {
        for damage in StagedDamage.allCases {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let command = stagedTwoMemberCommand()
            let failed = await HistoryScopeStorage.$failSaveAt.withValue(.acceptedFinalization) {
                await fixture.engine.submit(command)
            }
            assertStorageFailure(failed, stage: .finalization)
            try await fixture.store.close()

            let store = try await HistoryStore.open(
                at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
            let request = HistoryActionRecord.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: true)]
            let actions = try store.context.fetch(request)
            XCTAssertEqual(actions.count, 2)
            let first = try XCTUnwrap(actions.first)
            damage.apply(to: first, in: store.context)
            try store.context.save()
            let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
            host.hideOutcome = true
            let hostBytes = try Data(contentsOf: host.url)
            let receipt = try XCTUnwrap(host.receipts.first)
            let token = HistoryToken(scope: fixture.scope, generation: receipt.generation,
                                     sequence: receipt.sequence, command: receipt.command)
            try store.validateHostReceipts(for: fixture.scope) { _ in [token] }
            let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)

            for _ in 0..<2 {
                XCTAssertTrue(engine.snapshot.isSuspended, "\(damage)")
                XCTAssertFalse(engine.snapshot.canUndo, "\(damage)")
                XCTAssertTrue(try engine.historyPage(limit: 10).isEmpty, "\(damage)")
                XCTAssertThrowsError(try engine.beginRecoveryPlan(to: .group(command.id), using: .acceptedEffects))
                XCTAssertEqual(try store.inspectScope(fixture.scope).pendingRecoveryCount, 1)
                XCTAssertEqual(try store.requiredObjects(in: fixture.resource.storeID, limit: 10)
                    .objects.map(\.referenceCount), [2])
                guard case .failure(let failure) = await engine.reconcile() else {
                    XCTFail("Corrupt \(damage) was accepted")
                    return
                }
                XCTAssertEqual(failure.disposition, .suspended)
                XCTAssertEqual(try Data(contentsOf: host.url), hostBytes)
            }
            XCTAssertEqual(host.deliveryCount, 1)
            try await store.close()
        }
    }
    #endif
}

#if DEBUG
private enum StagedDamage: CaseIterable {
    case missingAction, ordinal, memberID, wrongOwner, inverseBytes, forwardDigest

    @MainActor func apply(to action: HistoryActionRecord, in context: NSManagedObjectContext) {
        switch self {
        case .missingAction: context.delete(action)
        case .ordinal: action.ordinal = 10
        case .memberID: action.memberID = UUID().uuidString
        case .wrongOwner: action.transactionKey = "other"
        case .inverseBytes: action.undoPayload = Data([13])
        case .forwardDigest: action.redoDigest = Data([9])
        }
    }
}
#endif
