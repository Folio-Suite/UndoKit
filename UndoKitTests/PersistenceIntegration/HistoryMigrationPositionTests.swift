// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryMigrationPositionTests: XCTestCase {
    // The released writer undid edits 130 and 129 before closing. The next Redo and
    // previous Undo therefore lie on opposite sides of the conversion batch boundary.
    func testLinearHistoryKeepsBothDirectionsAcrossMigrationAndReopen() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("Legacy", isDirectory: true)
        try Migration020Checks.unpack("linear", fixtures: Migration020Checks.fixtures, to: legacy)
        let source = legacy.appendingPathComponent("History.sqlite")
        let destination = root.appendingPathComponent("Current.sqlite")
        let identity = Migration020Fixture.working
        try await HistoryStore.migrate(from: source, to: destination, workingIdentity: identity)

        let host = try Migration020Fixture.host(in: legacy)
        let store = try await HistoryStore.open(at: destination, workingIdentity: identity, mode: .existing)
        let engine = try await store.openScope(Migration020Fixture.mainScope, mode: .existing, host: host)
        XCTAssertEqual(host.value, 128)
        XCTAssertEqual(host.deliveryCount, 132)
        XCTAssertTrue(engine.snapshot.canUndo)
        XCTAssertTrue(engine.snapshot.canRedo)
        _ = try Migration020Fixture.accepted(await engine.undo())
        XCTAssertEqual(host.value, 127)
        try await store.close()

        let restoredHost = try Migration020Fixture.host(in: legacy)
        let reopened = try await HistoryStore.open(at: destination, workingIdentity: identity, mode: .existing)
        let restored = try await reopened.openScope(Migration020Fixture.mainScope, mode: .existing, host: restoredHost)
        for expected in 128...130 {
            _ = try Migration020Fixture.accepted(await restored.redo())
            XCTAssertEqual(restoredHost.value, expected)
        }
        XCTAssertFalse(restored.snapshot.canRedo)
        XCTAssertEqual(restoredHost.deliveryCount, 136)
        try await reopened.close()
    }
}
