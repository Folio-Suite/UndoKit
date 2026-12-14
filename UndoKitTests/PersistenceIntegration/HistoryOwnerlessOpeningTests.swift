// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryOwnerlessOpeningTests: XCTestCase {
    func testTransferredPublishedHistoryRefusalDoesNotCreateALease() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Migration020Checks.unpack("acceptancePending", fixtures: Migration020Checks.fixtures, to: root)
        let url = root.appendingPathComponent("History.sqlite")
        try FileManager.default.removeItem(at: url.appendingPathExtension("owner"))
        let transferred = try Migration020Checks.originalFiles(root)
        do {
            let store = try await HistoryStore.open(
                at: url, workingIdentity: Migration020Fixture.working, mode: .existing)
            XCTFail("Opened an unsupported model for writing")
            try? await store.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .migrationRequired)
        }
        XCTAssertEqual(try Migration020Checks.originalFiles(root), transferred)
    }

    // The atomic rewrite preserves every byte but changes the file that would inherit the validation result.
    func testReplacementDuringOwnerlessPreflightRefusesWithoutRepeatingValidation() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("History.sqlite")
        let identity = UUID()
        let initial = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create)
        try await initial.close()
        let lease = url.appendingPathExtension("owner")
        try FileManager.default.removeItem(at: lease)
        let opening = HistoryStore.Opening(workingIdentity: identity, mode: .existing, limits: HistoryLimits())
        var validations = 0
        do {
            let store = try await HistoryStore.open(at: url, opening: opening, access: .readWrite) { _ in
                validations += 1
                XCTAssertFalse(FileManager.default.fileExists(atPath: lease.path))
                try Data(contentsOf: url).write(to: url, options: .atomic)
            }
            XCTFail("Opened a replacement with the previous file's validation")
            try? await store.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        XCTAssertEqual(validations, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lease.path))
        let retry = try await HistoryStore.open(at: url, opening: opening, access: .readWrite) { _ in
            validations += 1
        }
        try await retry.close()
        XCTAssertEqual(validations, 2)
    }
}
