// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKitPersistence
import XCTest

@MainActor final class StoreFilesTests: XCTestCase {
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

    func testWriterLeaseExcludesOtherWritersAndRepeatedReleasePreservesALaterOwner() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")

        let first = try StoreWriterLease.acquire(at: database)
        XCTAssertThrowsError(try StoreWriterLease.acquire(at: database)) { error in
            guard case StoreFiles.Failure.busy = error else {
                return XCTFail("Expected a busy owner lease, got \(error)")
            }
        }

        first.release()
        let next = try StoreWriterLease.acquire(at: database)
        defer { next.release() }
        first.release()
        XCTAssertThrowsError(try StoreWriterLease.acquire(at: database)) { error in
            guard case StoreFiles.Failure.busy = error else {
                return XCTFail("Repeated release lost a later writer's lease: \(error)")
            }
        }
        try next.validate()
    }

    func testOwnerlessPreflightDoesNotCreateAnOwner() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let owner = database.appendingPathExtension("owner")

        XCTAssertNil(try StoreWriterLease.preflight(at: database))
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.path))
    }

    func testLosingCreationRacePreservesExistingFilesAndReleasesTheAcquiredLease() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let owner = database.appendingPathExtension("owner")
        let contender = Data("winner's database".utf8)
        let establishedOwner = Data("winner's owner file".utf8)

        // The path was free before the creator tried to acquire its writer lease.
        try contender.write(to: database)
        XCTAssertThrowsError(try StoreWriterLease.acquire(at: database, creatingStore: true)) { error in
            guard case StoreFiles.Failure.identityConflict = error else {
                return XCTFail("Expected an occupied store path, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: database), contender)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owner.path))

        try establishedOwner.write(to: owner)
        XCTAssertThrowsError(try StoreWriterLease.acquire(at: database, creatingStore: true))
        XCTAssertEqual(try Data(contentsOf: owner), establishedOwner)
        let next = try StoreWriterLease.acquire(at: database)
        next.release()
    }

    func testFailedCreationCleanupPreservesAnArtifactReplacedDuringDatabaseClose() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let lease = try StoreWriterLease.acquire(at: database, creatingStore: true)
        defer { lease.release() }
        let staged = try HistoryDatabase(at: database, readOnly: false)
        let captured = try lease.captureCreationArtifacts()
        let replacement = Data("replacement database".utf8)

        XCTAssertThrowsError(try lease.cleanFailedCreation(captured) {
            try staged.close()
            try replacement.write(to: database, options: .atomic)
        })
        XCTAssertEqual(try Data(contentsOf: database), replacement)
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

        XCTAssertThrowsError(try StoreWriterLease.acquire(at: database)) { error in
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
