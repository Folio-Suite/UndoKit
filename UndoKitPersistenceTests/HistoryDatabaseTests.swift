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

    // A failed handoff cannot poison the live writer or publish stale metadata on retry.
    func testInterruptedCopyKeepsTheSourceWritableForAFreshCopy() throws {
        enum Interrupted: Error { case handoff }
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Source.sqlite")
        let attempt = directory.appendingPathComponent("Attempt.sqlite")
        let retry = directory.appendingPathComponent("Retry.sqlite")
        let writer = try HistoryDatabase(at: source, readOnly: false)
        try writer.setMigrationProvenance(Data("first".utf8))
        try writer.context.save()
        do {
            try writer.createClosedCopy(at: attempt) {
                XCTAssertTrue(FileManager.default.fileExists(atPath: attempt.path))
                throw Interrupted.handoff
            }
            XCTFail("Copy swallowed a failed handoff")
        } catch Interrupted.handoff {}
        // At this layer the failed attempt is still staged. HistoryStore owns its cleanup.
        XCTAssertTrue(FileManager.default.fileExists(atPath: attempt.path))
        XCTAssertEqual(try readProvenance(at: source), Data("first".utf8))
        let latest = Data("second".utf8)
        try writer.setMigrationProvenance(latest)
        try writer.context.save()
        try writer.createClosedCopy(at: retry) {}
        try writer.close()
        XCTAssertEqual(try readProvenance(at: source), latest)
        XCTAssertEqual(try readProvenance(at: retry), latest)
        XCTAssertThrowsError(try writer.setMigrationProvenance(Data())) { error in
            XCTAssertEqual((error as? HistoryDatabaseError)?.cause, .corruptHistory)
        }
        XCTAssertEqual(try readProvenance(at: source), latest)
    }
}
