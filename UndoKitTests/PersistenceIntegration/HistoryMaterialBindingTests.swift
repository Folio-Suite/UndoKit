// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

extension HistoryPersistenceFailureTests {
    func testInvalidPersistedHeadSuspendsUndoAndRedoBeforeHostDelivery() async throws {
        for kind in [HistoryDeliveryKind.undo, .redo] {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let command = HistoryCommand(fingerprint: Data([7]), payload: PersistenceEvidenceHost.payload(7))
            guard case .accepted = await fixture.engine.submit(command) else {
                XCTFail("Setup failed")
                return
            }
            let scope = try XCTUnwrap(fixture.store.context.fetch(HistoryScopeRecord.fetchRequest()).first)
            if kind == .undo {
                scope.undoHeadKey = UUID().uuidString
            } else {
                // The applied group exists but is ineligible for Redo.
                scope.redoHeadKey = command.id.uuidString
            }
            try fixture.store.context.save()
            let deliveries = fixture.host.deliveryCount
            let hostBytes = try Data(contentsOf: fixture.host.url)

            let result = kind == .undo ? await fixture.engine.undo() : await fixture.engine.redo()
            guard case .failure(let failure) = result else {
                XCTFail("Expected corrupt \(kind) head")
                return
            }
            XCTAssertEqual(failure.cause, .corruptHistory)
            XCTAssertEqual(failure.stage, .reconciliation)
            XCTAssertEqual(failure.disposition, .suspended)
            XCTAssertTrue(fixture.engine.snapshot.isSuspended)
            XCTAssertFalse(fixture.engine.snapshot.canUndo)
            XCTAssertFalse(fixture.engine.snapshot.canRedo)
            XCTAssertTrue(scope.suspended)
            XCTAssertEqual(fixture.host.deliveryCount, deliveries)
            XCTAssertEqual(try Data(contentsOf: fixture.host.url), hostBytes)
            let reconciliation = await fixture.engine.reconcile()
            XCTAssertEqual(reconciliation, .failure(failure))
            XCTAssertTrue(fixture.engine.snapshot.isSuspended)
            try await fixture.store.close()

            try await assertReopenedHeadRecovery(
                fixture, groupID: command.id, deliveries: deliveries, hostBytes: hostBytes)
        }
    }

    private func assertReopenedHeadRecovery(
        _ fixture: Fixture, groupID: UUID, deliveries: Int, hostBytes: Data
    ) async throws {
        let reopened = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity,
                                                   mode: .existing)
        let engine = try await reopened.openScope(fixture.scope, mode: .existing, host: fixture.host)
        XCTAssertTrue(engine.snapshot.isSuspended)
        XCTAssertFalse(engine.snapshot.canUndo)
        XCTAssertFalse(engine.snapshot.canRedo)
        let newCommand = HistoryCommand(fingerprint: Data([8]), payload: PersistenceEvidenceHost.payload(8))
        guard case .failure(let blocked) = await engine.submit(newCommand) else {
            XCTFail("Reopening allowed delivery with a damaged head")
            return
        }
        XCTAssertEqual(blocked.disposition, .suspended)
        XCTAssertEqual(fixture.host.deliveryCount, deliveries)
        XCTAssertEqual(try Data(contentsOf: fixture.host.url), hostBytes)

        let repaired = try XCTUnwrap(reopened.context.fetch(HistoryScopeRecord.fetchRequest()).first)
        repaired.undoHeadKey = groupID.uuidString
        repaired.redoHeadKey = nil
        try reopened.context.save()
        let recovery = await engine.reconcile()
        XCTAssertNil(recovery)
        XCTAssertFalse(engine.snapshot.isSuspended)
        XCTAssertTrue(engine.snapshot.canUndo)
        XCTAssertFalse(engine.snapshot.canRedo)
        try await reopened.close()
    }

    func testReopenedDamagedGroupRefusesUndoBeforeHostDelivery() async throws {
        for damage in ["missing member", "swapped ordinals", "wrong member", "wrong inverse", "wrong direction"] {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let group = HistoryCommand(fingerprint: Data([4, 7]), members: [
                HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
                HistoryMember(payload: PersistenceEvidenceHost.payload(7)),
            ])
            guard case .accepted = await fixture.engine.submit(group) else {
                XCTFail("Group failed")
                return
            }
            let request = HistoryActionRecord.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: true)]
            let actions = try fixture.store.context.fetch(request)
            guard actions.count == 2 else {
                XCTFail("Expected two action records")
                return
            }
            switch damage {
            case "missing member": fixture.store.context.delete(actions[1])
            case "swapped ordinals":
                actions[0].ordinal = 1
                actions[1].ordinal = 0
            case "wrong member": actions[1].memberID = UUID().uuidString
            case "wrong inverse":
                try swapPayloads(actions[0], "undo", actions[1], "undo")
            default:
                try swapPayloads(actions[0], "undo", actions[0], "redo")
            }
            try fixture.store.context.save()
            try await fixture.store.close()
            let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
            let before = try Data(contentsOf: host.url)
            let store = try await HistoryStore.open(
                at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
            let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
            guard case .failure(let failure) = await engine.undo() else {
                XCTFail(damage)
                return
            }
            XCTAssertEqual(failure.cause, .corruptHistory, damage)
            XCTAssertEqual(failure.disposition, .suspended, damage)
            _ = await engine.reconcile()
            XCTAssertTrue(engine.snapshot.isSuspended, damage)
            XCTAssertFalse(engine.snapshot.canUndo, damage)
            XCTAssertEqual(host.deliveryCount, fixture.host.deliveryCount, damage)
            XCTAssertEqual(try Data(contentsOf: host.url), before, damage)
            try await store.close()
        }
    }

    private func swapPayloads(_ lhs: HistoryActionRecord, _ left: String,
                              _ rhs: HistoryActionRecord, _ right: String) throws {
        for field in ["Family", "Version", "Payload", "Digest"] {
            let original = try XCTUnwrap(lhs.value(forKey: left + field))
            let replacement = try XCTUnwrap(rhs.value(forKey: right + field))
            lhs.setValue(replacement, forKey: left + field)
            rhs.setValue(original, forKey: right + field)
        }
    }

    func testIncompleteRedoRemainsSuspendedAfterRecordingBoundaryAndReopen() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let group = HistoryCommand(fingerprint: Data([4, 7]), members: [
            HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
            HistoryMember(payload: PersistenceEvidenceHost.payload(7)),
        ])
        guard case .accepted = await fixture.engine.submit(group),
              case .accepted = await fixture.engine.undo() else {
            XCTFail("Expected a reversible group")
            return
        }
        try fixture.engine.setRecording(.off)
        try fixture.engine.setRecording(.on, baseline: PersistenceEvidenceHost.payload(0))
        XCTAssertTrue(fixture.engine.snapshot.canRedo)
        let actions = try fixture.store.context.fetch(HistoryActionRecord.fetchRequest())
        let member = try XCTUnwrap(actions.first { $0.group?.commandID == group.id.uuidString })
        fixture.store.context.delete(member)
        try fixture.store.context.save()
        let deliveries = fixture.host.deliveryCount
        guard case .failure(let failure) = await fixture.engine.redo() else {
            XCTFail("Incomplete Redo reached delivery")
            return
        }
        XCTAssertEqual(failure.cause, .corruptHistory)
        _ = await fixture.engine.reconcile()
        XCTAssertTrue(fixture.engine.snapshot.isSuspended)
        try await fixture.store.close()
        let reopened = try await HistoryStore.open(
            at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
        let engine = try await reopened.openScope(fixture.scope, mode: .existing, host: fixture.host)
        XCTAssertTrue(engine.snapshot.isSuspended)
        XCTAssertFalse(engine.snapshot.canRedo)
        XCTAssertEqual(fixture.host.deliveryCount, deliveries)
        try await reopened.close()
    }

    func testRecoveryMaterialValidatesTheRequestedMemberInBothDirections() async throws {
        for fault in ["member ID", "duplicate ordinal", "owner key", "kind", "missing"] {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let baseline = HistoryCommand(fingerprint: Data([1]), payload: PersistenceEvidenceHost.payload(1))
            guard case .accepted = await fixture.engine.submit(baseline) else {
                XCTFail("Baseline failed")
                return
            }
            let checkpoint = try fixture.engine.createCheckpoint(
                name: "before", state: PersistenceEvidenceHost.payload(1))
            let group = HistoryCommand(fingerprint: Data([4, 7]), members: [
                HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
                HistoryMember(payload: PersistenceEvidenceHost.payload(7)),
            ])
            guard case .accepted = await fixture.engine.submit(group) else {
                XCTFail("Group failed")
                return
            }
            let forward = try fixture.engine.beginRecoveryPlan(from: .checkpoint(checkpoint.id),
                to: .group(group.id), using: .acceptedEffects)
            let reverse = try fixture.engine.beginRecoveryPlan(to: .group(baseline.id), using: .acceptedEffects)
            let before = try Data(contentsOf: fixture.host.url)
            let deliveries = fixture.host.deliveryCount
            for (plan, value) in [(forward, 4), (reverse, 1)] {
                let valid = try fixture.engine.recoveryMaterial(plan, groupID: group.id, ordinal: 0)
                XCTAssertEqual(valid.memberID, group.members[0].id)
                XCTAssertEqual(valid.payload, PersistenceEvidenceHost.payload(value))
            }

            try damageRecoveryMaterial(fault, groupID: group.id, baselineID: baseline.id, in: fixture.store.context)
            for plan in [forward, reverse] {
                XCTAssertThrowsError(
                    try fixture.engine.recoveryMaterial(plan, groupID: group.id, ordinal: 0), fault
                ) { error in
                    XCTAssertEqual((error as? HistoryFailure)?.cause, .corruptHistory, fault)
                    XCTAssertEqual((error as? HistoryFailure)?.disposition, .suspended, fault)
                }
                fixture.engine.releaseRecoveryPlan(plan)
            }
            XCTAssertEqual(fixture.host.deliveryCount, deliveries)
            XCTAssertEqual(try Data(contentsOf: fixture.host.url), before)
            try await fixture.store.close()
        }
    }

    private func damageRecoveryMaterial(
        _ fault: String, groupID: UUID, baselineID: UUID, in context: NSManagedObjectContext
    ) throws {
        let request = HistoryActionRecord.fetchRequest()
        request.predicate = NSPredicate(format: "group.commandID == %@", groupID.uuidString)
        request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: true)]
        let rows = try context.fetch(request)
        guard rows.count == 2 else {
            XCTFail("Expected two complete Actions")
            return
        }
        switch fault {
        case "member ID": rows[0].memberID = UUID().uuidString
        case "duplicate ordinal": rows[1].ordinal = 0
        case "owner key": rows[0].transactionKey = baselineID.uuidString
        case "kind": rows[0].kind = HistoryDeliveryKind.redo.rawValue
        default: context.delete(rows[0])
        }
        try context.save()
    }
}
