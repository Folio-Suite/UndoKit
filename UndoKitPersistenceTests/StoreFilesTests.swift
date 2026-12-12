// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import UndoKitPersistence
import XCTest

final class StoreFilesTests: XCTestCase {
    func testOrphanedJournalCannotBecomeAnOpeningSnapshot() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let journal = URL(fileURLWithPath: database.path + "-wal")
        let bytes = Data("orphaned journal".utf8)
        try bytes.write(to: journal)

        XCTAssertThrowsError(try StoreFiles.makeOpeningSnapshot(at: database)) { error in
            guard case StoreFiles.Failure.missing = error else {
                return XCTFail("Expected a missing database, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: database.path))
        XCTAssertEqual(try Data(contentsOf: journal), bytes)
    }

    func testWritableOwnerLeaseContendsUntilDescriptorIsClosed() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")

        var first = try StoreFiles.acquireOwner(at: database, writable: true, creatingStore: false)
        defer { if first >= 0 { _ = close(first) } }

        XCTAssertThrowsError(try StoreFiles.acquireOwner(at: database, writable: true, creatingStore: false)) { error in
            guard case StoreFiles.Failure.busy = error else {
                return XCTFail("Expected a busy owner lease, got \(error)")
            }
        }

        XCTAssertEqual(close(first), 0)
        first = -1
        let next = try StoreFiles.acquireOwner(at: database, writable: true, creatingStore: false)
        XCTAssertGreaterThanOrEqual(next, 0)
        XCTAssertEqual(close(next), 0)
    }

    func testAbsentOwnerPathCanBeCheckedWithoutCreatingIt() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let owner = database.appendingPathExtension("owner")

        let descriptor = try StoreFiles.acquireOwner(at: database, writable: true,
            creatingStore: false, createIfMissing: false)

        XCTAssertEqual(descriptor, -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.path))
    }

    func testOwnerSymlinkIsRefusedWithoutChangingItsTarget() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let owner = database.appendingPathExtension("owner")
        let target = directory.appendingPathComponent("owner-target")
        let original = Data("leave this file alone".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: owner, withDestinationURL: target)

        XCTAssertThrowsError(try StoreFiles.acquireOwner(at: database, writable: true, creatingStore: false)) { error in
            guard case StoreFiles.Failure.unavailable = error else {
                return XCTFail("Expected refusal of a symlink owner file, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    // Recovery needs the durable journals. Shared memory belongs to the processes that opened the source.
    func testOpeningSnapshotCopiesDataAndJournalsInIsolationWithoutSharedMemory() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let databaseBytes = Data("SQLite format 3\0database".utf8)
        let walBytes = Data("wal contents".utf8)
        let journalBytes = Data("journal contents".utf8)
        try databaseBytes.write(to: database)
        try walBytes.write(to: URL(fileURLWithPath: database.path + "-wal"))
        try journalBytes.write(to: URL(fileURLWithPath: database.path + "-journal"))
        try Data("shared memory must not be captured".utf8)
            .write(to: URL(fileURLWithPath: database.path + "-shm"))

        let snapshot = try StoreFiles.makeOpeningSnapshot(at: database)
        defer { try? FileManager.default.removeItem(at: snapshot.directory) }

        XCTAssertNotEqual(snapshot.directory, directory)
        XCTAssertEqual(try Data(contentsOf: snapshot.database), databaseBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: snapshot.database.path + "-wal")), walBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: snapshot.database.path + "-journal")), journalBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.database.path + "-shm"))

        let changedBytes = Data("source changed after capture".utf8)
        try changedBytes.write(to: database)
        XCTAssertEqual(try Data(contentsOf: snapshot.database), databaseBytes)
        XCTAssertEqual(try Data(contentsOf: database), changedBytes)
    }
}
