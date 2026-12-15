// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

// Mixed-family delivery gives the host control of the effect format. A one-byte command
// produces distinct, signed decimal Undo and Redo effects that can be replayed directly.
private actor AdditionHost {
    private var receipts: [HistoryToken: HistoryHostOutcome] = [:]
    private(set) var deliveries = 0

    func deliver(_ delivery: HistoryDelivery) -> HistoryHostOutcome {
        deliveries += 1
        var effects: [HistoryEffect] = []
        for member in delivery.members {
            guard let amount = member.payload.data.first else { return .rejected }
            func delta(_ value: Int) -> HistoryPayload {
                HistoryPayload(family: member.payload.family, data: Data(String(value).utf8))
            }
            effects.append(HistoryEffect(memberID: member.id, undo: delta(-Int(amount)), redo: delta(Int(amount))))
        }
        let receipt = HistoryHostOutcome.accepted(effects)
        receipts[delivery.token] = receipt
        return receipt
    }

    func outcome(for token: HistoryToken) -> HistoryHostOutcome { receipts[token] ?? .unresolved }
}

@MainActor final class HistorySessionReconstructionTests: XCTestCase {
    private func openSession(host: AdditionHost) async throws -> HistorySession {
        let directory = try sessionTestDirectory()
        let owners = HistorySessions()
        addTeardownBlock {
            await owners.closeAll()
            try? FileManager.default.removeItem(at: directory)
        }
        let operations = try ["left", "right"].map { try sessionTestOperation(SessionTestHost(), family: $0).erased }
        return await owners.open(documentURL: directory, mode: .create, lease: SessionTestLease()) {
            HistorySessionSetup(configuration: applicationConfig(directory), operations: operations,
                atomicGroupExecutor: { await host.deliver($0) }, atomicOutcomeLookup: { await host.outcome(for: $0) })
        }
    }

    private func addition(_ left: UInt8, _ right: UInt8) -> HistoryCommand {
        HistoryCommand(fingerprint: Data([left, right]), members: [
            HistoryMember(payload: HistoryPayload(family: "left", data: Data([left]))),
            HistoryMember(payload: HistoryPayload(family: "right", data: Data([right]))),
        ], presentation: payload(Int(left) + Int(right)))
    }

    private func effects(_ step: HistoryRecoveryStep, plan: HistoryRecoveryPlan, command: HistoryCommand,
                         reader: any HistoryReading) throws -> [Int] {
        XCTAssertEqual(step.memberCount, command.members.count)
        return try command.members.enumerated().map { ordinal, expected in
            let material = try reader.recoveryMaterial(plan, groupID: step.groupID, ordinal: ordinal)
            XCTAssertEqual(material.memberID, expected.id)
            XCTAssertEqual(material.ordinal, ordinal)
            XCTAssertEqual(material.payload.family, expected.payload.family)
            return try JSONDecoder().decode(Int.self, from: material.payload.data)
        }
    }

    private func checkPath(_ reader: any HistoryReading, _ identity: HistoryReadIdentity,
                           _ firstID: UUID, _ lastID: UUID) throws {
        let branch = try reader.branchPage(.ancestry(from: nil), limit: 2)
        XCTAssertEqual(branch.position.identity, identity)
        XCTAssertEqual(branch.position.nextUndo, lastID)
        XCTAssertEqual(branch.nodes.map(\.entry.groupID), [lastID, firstID])
        XCTAssertEqual(branch.nodes.map(\.entry.memberCount), [2, 2])
    }

    func testPagedReconstructionAndActionNamesReferToTheSameAcceptedGroups() async throws {
        let host = AdditionHost()
        let session = try await openSession(host: host)
        let reader: any HistoryReading = session.advanced
        let retention: any HistoryRetentionManaging = session.advanced
        let start = try retention.createCheckpoint(id: UUID(), name: "Start", state: payload(0))
        let first = addition(1, 2), last = addition(4, 5)
        assertAccepted(await session.advanced.submit(first))
        assertAccepted(await session.advanced.submit(last))
        let entries = try reader.historyPage(limit: 2)
        let firstID = try XCTUnwrap(entries.first?.groupID)
        let lastID = try XCTUnwrap(entries.last?.groupID)
        let identity = try reader.readIdentity()
        XCTAssertEqual(identity.latestGroupID, lastID)
        try checkPath(reader, identity, firstID, lastID)
        XCTAssertEqual(try reader.presentation(forGroup: firstID), payload(3))
        let labels = try reader.nativeActionNames { label in
            String(bytes: label.data, encoding: .utf8).map { "Add " + $0 }
        }
        XCTAssertEqual(labels.names.undo, "Add 9")
        XCTAssertEqual(labels.snapshot, session.snapshot)

        let plan = try reader.beginRecoveryPlan(
            from: .checkpoint(start.id), to: .group(lastID), using: .acceptedEffects)
        let baseline = try XCTUnwrap(reader.recoveryCheckpoint(plan))
        var value = try JSONDecoder().decode(Int.self, from: baseline.state.data)
        let page = try reader.recoveryPage(plan, limit: 1)
        XCTAssertEqual(page.steps.map(\.groupID), [firstID])
        let next = try reader.recoveryPage(plan, after: XCTUnwrap(page.nextCursor), limit: 1)
        XCTAssertEqual(next.steps.map(\.groupID), [lastID])
        XCTAssertNil(next.nextCursor)
        let firstPair = try effects(XCTUnwrap(page.steps.first), plan: plan, command: first, reader: reader)
        XCTAssertEqual(firstPair, [1, 2])
        value += firstPair.reduce(0, +)
        XCTAssertEqual(value, 3)
        let lastPair = try effects(XCTUnwrap(next.steps.first), plan: plan, command: last, reader: reader)
        XCTAssertEqual(lastPair, [4, 5])
        value += lastPair.reduce(0, +)
        XCTAssertEqual(value, 12)
        reader.releaseRecoveryPlan(plan)
        XCTAssertThrowsError(try reader.recoveryPage(plan, limit: 1))

        let reverse = try reader.beginRecoveryPlan(to: .group(firstID), using: .acceptedEffects)
        let step = try XCTUnwrap(reader.recoveryPage(reverse, limit: 1).steps.first)
        XCTAssertEqual(try effects(step, plan: reverse, command: last, reader: reader), [-4, -5])
        reader.cancelRecoveryPlan(reverse)
        XCTAssertThrowsError(try reader.recoveryPage(reverse, limit: 1))
        XCTAssertEqual(try reader.readIdentity(), identity)
        let deliveries = await host.deliveries
        XCTAssertEqual(deliveries, 2)
    }
}
