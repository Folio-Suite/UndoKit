// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import UndoKitPersistence
import XCTest

@MainActor final class PersistenceRecoveryTests: XCTestCase {
    func testInvalidDatabaseIsRejectedWithoutChangingItsBytes() throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("History.sqlite")
        let bytes = Data("not a SQLite database".utf8)
        try bytes.write(to: database)

        XCTAssertThrowsError(try StoreFiles.validateExistingDatabase(at: database)) { error in
            guard case StoreFiles.Failure.corrupt = error else {
                return XCTFail("Expected corrupt database refusal, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: database), bytes)
    }

    // ENOTDIR is an inspection failure. Treating it like ENOENT could authorize a replacement.
    func testInaccessibleParentCannotMasqueradeAsAnAbsentStore() async throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let obstacle = directory.appendingPathComponent("File")
        let bytes = Data("preserve".utf8)
        try bytes.write(to: obstacle)
        let destination = obstacle.appendingPathComponent("Migrated.sqlite")
        XCTAssertThrowsError(try StoreFiles.makeOpeningSnapshot(at: destination)) { error in
            guard case StoreFiles.Failure.unavailable = error else {
                return XCTFail("Expected an inaccessible snapshot source, got \(error)")
            }
        }

        let source = directory.appendingPathComponent("Original.sqlite")
        try writeDatabase(at: source, provenance: bytes)
        let original = try Data(contentsOf: source)
        do {
            try await StoreMigration.run(from: source, to: destination, convert: { _, _, _ in
                XCTFail("Conversion started without an accessible destination")
            }, readProvenance: { try readProvenance(at: $0) }, checkpoint: { _ in
                XCTFail("Migration advanced with an inaccessible destination")
            })
            XCTFail("Accepted a migration inside a file")
        } catch StoreMigration.Failure.fileOperation {}
        XCTAssertEqual(try Data(contentsOf: obstacle), bytes)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try readProvenance(at: source), bytes)
    }

    func testMigrationRefusesBusySourceOwnerAndPreservesSource() async throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Original.sqlite")
        let destination = directory.appendingPathComponent("Migrated.sqlite")
        let provenance = Data("original".utf8)
        try writeDatabase(at: source, provenance: provenance)
        let original = try Data(contentsOf: source)
        let owner = try StoreFiles.acquireOwner(at: source, writable: true, creatingStore: false)
        defer { _ = close(owner) }

        do {
            try await StoreMigration.run(from: source, to: destination, convert: { _, _, _ in
                XCTFail("A migration ran while the source owner was busy")
            }, readProvenance: { try readProvenance(at: $0) }, checkpoint: { _ in
                XCTFail("A busy source reached a migration checkpoint")
            })
            XCTFail("Accepted a migration while the source owner was busy")
        } catch StoreMigration.Failure.sourceOwnerBusy {}

        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try readProvenance(at: source), provenance)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathExtension("owner").path))
    }
}
