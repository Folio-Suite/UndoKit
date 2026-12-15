// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

extension HistoryPersistenceFailureTests {
    func testBranchPagesKeepEffectsAndStateUnloaded() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await seedHistory(fixture.engine)
        try checkColdReads(fixture.engine, in: fixture.store.context)
        try await fixture.store.close()
    }

    func testMissingLinksOnAnOlderUntrackedPathCannotProveARoot() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let engine = fixture.engine
        for value in 1...3 {
            if value == 3 {
                guard case .accepted = await engine.undo() else {
                    XCTFail("Expected Undo to create a fork")
                    return
                }
            }
            let command = HistoryCommand(fingerprint: Data(String(value).utf8),
                                         payload: PersistenceEvidenceHost.payload(value))
            guard case .accepted = await engine.submit(command) else {
                XCTFail("Could not create group")
                return
            }
        }
        // Older untracked stores have acceptance links but no ordinary position links.
        let context = fixture.store.context
        let scope = try XCTUnwrap(context.fetch(HistoryScopeRecord.fetchRequest()).first)
        scope.positionTracked = false
        for row in try context.fetch(HistoryOperationRecord.fetchRequest()) {
            row.previousUndoKey = nil
        }
        try context.save()
        let page = try engine.branchPage(.ancestry(from: nil), limit: 3)
        XCTAssertEqual(page.nodes.map(\.parent), [.unavailable])
        XCTAssertEqual(try engine.historyPage(limit: 4).map(\.kind), [.command, .command, .undo, .command])
        try await fixture.store.close()
    }

    private func seedHistory(_ engine: HistoryEngine) async throws {
        let count = ProcessInfo.processInfo.environment["UNDOKIT_SCALE_SMOKE"] == "1" ? 1_024 : 32
        for value in 1...count {
            let command = HistoryCommand(fingerprint: Data(String(value).utf8),
                                         payload: PersistenceEvidenceHost.payload(value))
            let result = await engine.submit(command)
            guard case .accepted = result else {
                XCTFail("Could not create group \(value)")
                return
            }
        }
        _ = try engine.createCheckpoint(name: "Latest", state: payload(count))
    }

    private func checkColdReads(_ engine: HistoryEngine, in context: NSManagedObjectContext) throws {
        // Start with a cold identity map and keep every object fetched during browsing.
        XCTAssertFalse(context.hasChanges)
        context.reset()
        context.retainsRegisteredObjects = true
        defer {
            // Empty the test's strong identity map before switching back to weak registrations.
            context.reset()
            context.retainsRegisteredObjects = false
        }
        let page = try engine.branchPage(.ancestry(from: nil), limit: 3)
        XCTAssertEqual(page.nodes.count, 3)
        XCTAssertEqual(try engine.branchPage(.tips, limit: 3).nodes.count, 1)
        XCTAssertEqual(try engine.branchPage(.checkpoints, limit: 1).checkpoints.count, 1)
        let loaded = context.registeredObjects
        XCTAssertFalse(loaded.contains { $0 is HistoryActionRecord || $0 is HistoryCheckpointRecord })
        // At most the three groups on this page and the next parent.
        XCTAssertEqual(loaded.filter { $0 is HistoryOperationRecord }.count, 4)
    }
}
