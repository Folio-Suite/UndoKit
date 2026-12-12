// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import UndoKitPersistence
import XCTest

@MainActor final class HistoryDatabaseTests: XCTestCase {
    func testReadOnlyOpenOfMissingStoreCannotCreateAReplacement() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appendingPathComponent("Missing.sqlite")

        XCTAssertThrowsError(try readProvenance(at: missing)) { error in
            guard let failure = error as? HistoryDatabaseError else {
                return XCTFail("Expected a database error, got \(error)")
            }
            XCTAssertEqual(failure.cause, .unavailableStore)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testClosedCopyRetainsCommittedProvenanceAfterSourceChanges() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("History.sqlite")
        let copy = directory.appendingPathComponent("Copy.sqlite")
        let original = Data("before copy".utf8)
        let updated = Data("after copy".utf8)
        let writer = try HistoryDatabase(at: source, readOnly: false)
        try writer.setMigrationProvenance(original)
        try writer.context.save()
        try writer.createClosedCopy(at: copy) {}
        try writer.setMigrationProvenance(updated)
        try writer.context.save()
        try writer.close()

        // Only the published database travels to the recipient.
        let received = directory.appendingPathComponent("Received.sqlite")
        try FileManager.default.copyItem(at: copy, to: received)
        XCTAssertEqual(try readProvenance(at: received), original)
        XCTAssertEqual(try readProvenance(at: source), updated)
    }
}
