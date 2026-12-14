// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

extension HistoryPersistenceFailureTests {
    #if DEBUG
    func testRecordingOffFinalSaveRollsBackTheWholeBoundaryAndReopensOnce() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let engine = fixture.engine
        try engine.setRecording(.off)
        let scope = try engine.history.scopeRecord()
        let previous = scope.latestAcceptedSequence
        let version = scope.committedVersion
        let command = HistoryCommand(fingerprint: Data([7]), payload: PersistenceEvidenceHost.payload(7))
        let failed = await HistoryScopeStorage.$failSaveAt.withValue(.acceptedFinalization) {
            await engine.submit(command)
        }
        assertStorageFailure(failed, stage: .finalization)
        let context = fixture.store.context
        XCTAssertEqual(try context.fetch(HistoryOperationRecord.fetchRequest()).first?.stage, "acceptancePending")
        XCTAssertEqual(try context.count(for: HistoryRetiredCommandRecord.fetchRequest()), 0)
        XCTAssertEqual(try context.count(for: HistoryGapRecord.fetchRequest()), 0)
        XCTAssertEqual(scope.latestAcceptedSequence, previous)
        XCTAssertEqual(scope.committedVersion, version)
        XCTAssertEqual(fixture.host.applicationCount, 1)
        try await fixture.store.close()

        let reopened = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity,
                                                   mode: .existing)
        let restored = try await reopened.openScope(fixture.scope, mode: .existing, host: fixture.host)
        XCTAssertFalse(restored.snapshot.canUndo)
        XCTAssertEqual(try reopened.context.count(for: HistoryOperationRecord.fetchRequest()), 0)
        XCTAssertEqual(try reopened.context.count(for: HistoryRetiredCommandRecord.fetchRequest()), 1)
        XCTAssertEqual(try reopened.context.count(for: HistoryGapRecord.fetchRequest()), 1)
        guard case .accepted(let receipt) = await restored.submit(command) else {
            XCTFail("Lost the original receipt on reopening")
            return
        }
        XCTAssertEqual(receipt.token.sequence, fixture.host.receipts.first?.sequence)
        XCTAssertEqual(fixture.host.deliveryCount, 1)
        XCTAssertFalse(restored.snapshot.canUndo)
        try await reopened.close()
    }
    #endif

    func testInvalidStageOrScopeCannotPartiallyRetireAnOperation() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let command = HistoryCommand(fingerprint: Data([1]), payload: PersistenceEvidenceHost.payload(1))
        guard case .accepted = await fixture.engine.submit(command) else {
            XCTFail("Setup failed")
            return
        }
        let context = fixture.store.context
        let operation = try XCTUnwrap(context.fetch(HistoryOperationRecord.fetchRequest()).first)
        let history = fixture.engine.history
        let other = HistoryScopeStorage(store: fixture.store, scope: UUID(), limits: HistoryLimits())
        XCTAssertThrowsError(try other.stageRetirement(of: operation, for: .pruning))
        XCTAssertThrowsError(try history.stageRetirement(of: operation, for: .recordingOff))
        XCTAssertFalse(context.hasChanges)

        operation.stage = "prepared"
        XCTAssertThrowsError(try history.stageRetirement(of: operation, for: .pruning))
        operation.recordsAction = false
        XCTAssertThrowsError(try history.stageRetirement(of: operation, for: .recordingOff))
        XCTAssertEqual(operation.stage, "prepared", "The helper rolled back caller changes")
        XCTAssertTrue(context.hasChanges)
        XCTAssertFalse(operation.isDeleted)
        XCTAssertEqual(try context.count(for: HistoryRetiredCommandRecord.fetchRequest()), 0)
        XCTAssertEqual(try context.count(for: HistoryGapRecord.fetchRequest()), 0)
        context.rollback()
        let staged = try history.stageRetirement(of: operation, for: .pruning)
        XCTAssertEqual(staged.groupID, command.id)
        XCTAssertTrue(context.hasChanges)
        context.rollback()
        XCTAssertEqual(try context.count(for: HistoryOperationRecord.fetchRequest()), 1)
        XCTAssertEqual(try context.count(for: HistoryRetiredCommandRecord.fetchRequest()), 0)
        XCTAssertEqual(try context.count(for: HistoryGapRecord.fetchRequest()), 0)
        try await fixture.store.close()
    }

    func testRetiredReceiptAndSingleEffectGapSurviveReopenOnBothPaths() async throws {
        for recordingOff in [true, false] {
            // Recording Off reserves both inverse payloads. Pruning protects just the latest group.
            let limits = HistoryLimits(maxUndoGroups: recordingOff ? 2 : 1)
            let fixture = try await makeFixture(limits: limits)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let engine = fixture.engine
            let before = try engine.createCheckpoint(name: "Before", state: PersistenceEvidenceHost.payload(0))
            if recordingOff { try engine.setRecording(.off) }
            let command = HistoryCommand(fingerprint: Data([1]), payload: PersistenceEvidenceHost.payload(1))
            let submitted = await engine.submit(command)
            guard case .accepted(let receipt) = submitted else {
                XCTFail("Expected acceptance for recordingOff=\(recordingOff), got \(submitted)")
                return
            }
            let after: UUID
            if recordingOff {
                after = try XCTUnwrap(engine.setRecording(.on, baseline: PersistenceEvidenceHost.payload(1)))
            } else {
                after = try engine.createCheckpoint(name: "After", state: PersistenceEvidenceHost.payload(1)).id
            }
            let tip = HistoryCommand(fingerprint: Data([2]), payload: PersistenceEvidenceHost.payload(2))
            guard case .accepted = await engine.submit(tip) else {
                XCTFail("Tip failed")
                return
            }
            if !recordingOff {
                let result = try engine.consolidateHistory(through: after,
                    policy: HistoryRetentionPolicy(targetDetailedGroups: 0, keptCheckpointIDs: [before.id]))
                XCTAssertEqual(result.removedGroups, 1)
            }
            try await fixture.store.close()
            let reopened = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity,
                                                       mode: .existing, limits: limits)
            let restored = try await reopened.openScope(fixture.scope, mode: .existing, host: fixture.host)
            let retry = await restored.submit(command)
            XCTAssertEqual(retry, .accepted(receipt))
            let changed = HistoryCommand(id: command.id, fingerprint: Data([9]),
                                         payload: PersistenceEvidenceHost.payload(9))
            guard case .failure(let failure) = await restored.submit(changed) else {
                XCTFail("Retired identity allowed changed intent")
                return
            }
            XCTAssertEqual(failure.cause, .identityConflict)
            XCTAssertEqual(fixture.host.deliveryCount, 2)
            XCTAssertEqual(fixture.host.value, 2)
            try checkGap(in: reopened, receipt: receipt)
            try checkRecoveryAcrossGap(restored, before: before.id, after: after, tip: tip.id)
            try await reopened.close()
        }
    }

    private func checkGap(in reopened: HistoryStore, receipt: HistoryReceipt) throws {
        let gaps = try reopened.context.fetch(HistoryGapRecord.fetchRequest())
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps.first?.lowerExclusiveSequence, receipt.token.sequence - 1)
        XCTAssertEqual(gaps.first?.upperInclusiveSequence, receipt.token.sequence)
    }

    private func checkRecoveryAcrossGap(_ engine: HistoryEngine, before: UUID, after: UUID, tip: UUID) throws {
        XCTAssertThrowsError(try engine.beginRecoveryPlan(from: .checkpoint(before), to: .group(tip),
                                                          using: .acceptedEffects)) { error in
            XCTAssertEqual((error as? HistoryFailure)?.cause, .compatibility)
        }
        XCTAssertEqual(try engine.checkpoint(id: before)?.state, PersistenceEvidenceHost.payload(0))
        let plan = try engine.beginRecoveryPlan(from: .checkpoint(after), to: .group(tip), using: .acceptedEffects)
        defer { engine.releaseRecoveryPlan(plan) }
        XCTAssertEqual(try engine.recoveryMaterial(plan, groupID: tip, ordinal: 0).payload,
                       PersistenceEvidenceHost.payload(2))
    }
}
