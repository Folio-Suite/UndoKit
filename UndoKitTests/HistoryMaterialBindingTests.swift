// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

extension HistoryPersistenceFailureTests {
    func testReopenedDamagedGroupRefusesUndoBeforeHostDelivery() async throws {
        for damage in ["missing member", "swapped ordinals", "wrong member", "wrong inverse"] {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let group = HistoryCommand(fingerprint: Data([4, 7]), members: [
                HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
                HistoryMember(payload: PersistenceEvidenceHost.payload(7))
            ])
            guard case .accepted = await fixture.engine.submit(group) else { return XCTFail("Group failed") }
            let request = HistoryActionRecord.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: true)]
            let actions = try fixture.store.context.fetch(request)
            guard actions.count == 2 else { return XCTFail("Expected two action records") }
            switch damage {
            case "missing member": fixture.store.context.delete(actions[1])
            case "swapped ordinals":
                actions[0].ordinal = 1
                actions[1].ordinal = 0
            case "wrong member": actions[1].memberID = UUID().uuidString
            default:
                actions[1].undoPayload = actions[0].undoPayload
                actions[1].undoDigest = actions[0].undoDigest
            }
            try fixture.store.context.save()
            try await fixture.store.close()
            let host = try PersistenceEvidenceHost(directory: fixture.directory, resource: fixture.resource)
            let before = try Data(contentsOf: host.url)
            let store = try await HistoryStore.open(at: fixture.store.url, workingIdentity: fixture.identity, mode: .existing)
            let engine = try await store.openScope(fixture.scope, mode: .existing, host: host)
            guard case .failure(let failure) = await engine.undo() else { return XCTFail(damage) }
            XCTAssertEqual(failure.cause, .corruptHistory, damage)
            XCTAssertEqual(failure.disposition, .suspended, damage)
            XCTAssertEqual(try Data(contentsOf: host.url), before, damage)
            try await store.close()
        }
    }

    func testRecoveryMaterialValidatesTheRequestedMemberInBothDirections() async throws {
        for fault in ["member ID", "duplicate ordinal", "owner key", "kind", "missing"] {
            let fixture = try await makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let baseline = HistoryCommand(fingerprint: Data([1]), payload: PersistenceEvidenceHost.payload(1))
            guard case .accepted = await fixture.engine.submit(baseline) else { return XCTFail("Baseline failed") }
            let checkpoint = try fixture.engine.createCheckpoint(name: "before", state: PersistenceEvidenceHost.payload(1))
            let group = HistoryCommand(fingerprint: Data([4,7]), members: [
                HistoryMember(payload: PersistenceEvidenceHost.payload(4)),
                HistoryMember(payload: PersistenceEvidenceHost.payload(7))
            ])
            guard case .accepted = await fixture.engine.submit(group) else { return XCTFail("Group failed") }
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

            let request = HistoryActionRecord.fetchRequest()
            request.predicate = NSPredicate(format: "group.commandID == %@", group.id.uuidString)
            request.sortDescriptors = [NSSortDescriptor(key: #keyPath(HistoryActionRecord.ordinal), ascending: true)]
            let rows = try fixture.store.context.fetch(request)
            guard rows.count == 2 else { return XCTFail("Expected two complete Actions") }
            switch fault {
            case "member ID": rows[0].memberID = UUID().uuidString
            case "duplicate ordinal": rows[1].ordinal = 0
            case "owner key": rows[0].transactionKey = baseline.id.uuidString
            case "kind": rows[0].kind = HistoryDeliveryKind.redo.rawValue
            default: fixture.store.context.delete(rows[0])
            }
            try fixture.store.context.save()
            for plan in [forward, reverse] {
                XCTAssertThrowsError(try fixture.engine.recoveryMaterial(plan, groupID: group.id, ordinal: 0), fault) { error in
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
}
