// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension HistoryApplicationSessionTests {
    func testReopeningRequiresTheEffectReaderForEachAvailableDirection() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let host = SessionTestHost()
        let lease = SessionTestLease()
        let original = try sessionTestOperation(host)
        let changed = try HistoryOperation<Int>(
            operation: original.erased.operation, commandCodec: .json(),
            effectCodec: .json(identifier: "changed"), handler: host,
            fingerprint: { try JSONEncoder().encode($0) })
        let config = applicationConfig(directory)
        let initial = await owners.open(configuration: config, lease: lease, operations: [original.erased])
        let commands = try initial.commands(for: original)
        assertAccepted(await commands.submit(3))
        await initial.close()
        let existing = applicationConfig(
            directory, scope: config.scope, working: config.workingIdentity, mode: .existing)
        for undo in [true, false] {
            let blocked = await owners.open(configuration: existing, lease: lease, operations: [changed.erased])
            XCTAssertEqual(blocked.status.phase, .blocked)
            XCTAssertEqual(blocked.status.issue?.cause, .compatibility)
            XCTAssertFalse(blocked.status.canUndo || blocked.status.canRedo)
            XCTAssertThrowsError(try blocked.commands(for: changed))
            guard case .unexecuted = await blocked.undo() else {
                XCTFail("A blocked session must not attempt delivery")
                return
            }
            await blocked.close()
            let restored = await owners.open(configuration: existing, lease: lease, operations: [original.erased])
            XCTAssertEqual(restored.status.phase, .ready)
            if undo { assertAccepted(await restored.undo()) } else { assertAccepted(await restored.redo()) }
            await restored.close()
        }
        let deliveries = await host.delivered()
        XCTAssertEqual(deliveries, [3, -3, 3])
    }

    // The first Undo exposes a command whose reader is missing. The available Redo still has its reader.
    func testUndoExposingOlderFamilyRechecksTheNewHead() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let host = SessionTestHost()
        let old = try sessionTestOperation(host, family: "old")
        let current = try sessionTestOperation(host, family: "current")
        let config = applicationConfig(directory)
        let both = [old.erased, current.erased]
        let initial = await owners.open(configuration: config, lease: lease, operations: both)
        let first = try initial.commands(for: old)
        let second = try initial.commands(for: current)
        assertAccepted(await first.submit(3))
        assertAccepted(await second.submit(4))
        await initial.close()
        let existing = applicationConfig(
            directory, scope: config.scope, working: config.workingIdentity, mode: .existing)
        let limited = await owners.open(configuration: existing, lease: lease, operations: [current.erased])
        assertAccepted(await limited.undo())
        XCTAssertFalse(limited.status.canUndo)
        XCTAssertTrue(limited.status.canRedo)
        let branch = try limited.advanced.branchPage(.ancestry(from: nil), limit: 2)
        let originals = try limited.advanced.historyPage(limit: 2)
        XCTAssertNil(branch.position.nextUndo)
        XCTAssertEqual(branch.position.nextRedo, originals.last?.groupID)
        XCTAssertEqual(branch.nodes.first?.entry, originals.first)
        guard case .unexecuted(let failure) = await limited.undo() else {
            XCTFail("Missing reader must prevent delivery")
            return
        }
        XCTAssertEqual(failure.cause, .compatibility)
        await limited.close()
        let restored = await owners.open(configuration: existing, lease: lease, operations: both)
        assertAccepted(await restored.undo())
        let deliveries = await host.delivered()
        XCTAssertEqual(deliveries, [3, 4, -4, -3])
        await restored.close()
    }
}
