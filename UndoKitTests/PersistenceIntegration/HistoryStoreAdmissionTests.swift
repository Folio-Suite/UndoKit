// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryStoreAdmissionTests: XCTestCase {
    // A failed open releases its reservation. A second open of a live scope cannot steal it.
    func testRefusedStoreAndScopeOpensLeaveTheOriginalOwnerUsable() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let identity = UUID(), scope = UUID()
        do {
            _ = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create,
                limits: HistoryLimits(maxReadPage: 0))
            XCTFail("Created a store with an unusable page limit")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .invalidInput)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let store = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create,
            limits: HistoryLimits(maxReadPage: 1))
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        do {
            _ = try await store.openScope(scope, mode: .existing, host: host)
            XCTFail("Opened a nonexistent scope")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        let engine = try await store.openScope(scope, mode: .create, host: host)
        do {
            _ = try await store.openScope(scope, mode: .existing, host: host)
            XCTFail("A second engine claimed a live scope")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        _ = await engine.submit(HistoryCommand(fingerprint: Data([1]), payload: payload(1)))
        XCTAssertThrowsError(try store.historyPage(scope: scope, limit: 2)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .capacity)
        }
        XCTAssertEqual(try store.historyPage(scope: scope, limit: 1).map(\.sequence), [1])
        XCTAssertEqual(host.deliveries, 1)
        try await store.close()
        XCTAssertThrowsError(try store.historyPage(scope: scope, limit: 1)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
        }
    }
}
