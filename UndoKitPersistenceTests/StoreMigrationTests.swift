// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKitPersistence
import XCTest

@MainActor final class StoreMigrationTests: XCTestCase {
    // A readable copy alone cannot prove which source the migration would retire.
    func testMissingStagedReceiptRefusesPublicationWithoutRetiringSource() async throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Original.sqlite")
        let destination = directory.appendingPathComponent("Migrated.sqlite")
        try writeDatabase(at: source, provenance: Data("original".utf8))
        let original = try Data(contentsOf: source)

        do {
            try await StoreMigration.run(from: source, to: destination, convert: { _, staged, _ in
                let database = try HistoryDatabase(at: staged, readOnly: false, standalone: true)
                try database.close()
            }, readProvenance: { try readProvenance(at: $0) }, checkpoint: { _ in
                XCTFail("An unverified copy reached publication")
            })
            XCTFail("Accepted a database without a migration receipt")
        } catch StoreMigration.Failure.conflict {}

        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathExtension("retired").path))
    }

    // A cooperating writer can lock the replacement owner even while migration holds the old inode.
    func testOwnerReplacementBeforePublicationRequiresAFreshMigration() async throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Original.sqlite")
        let owner = source.appendingPathExtension("owner")
        let destination = directory.appendingPathComponent("Migrated.sqlite")
        try writeDatabase(at: source, provenance: Data("original".utf8))
        let original = try Data(contentsOf: source)
        try Data().write(to: owner)
        let replacement = Data("new owner".utf8)
        do {
            try await StoreMigration.run(from: source, to: destination, convert: convertDatabase,
                readProvenance: { try readProvenance(at: $0) }, checkpoint: { phase in
                    if case .beforePublish = phase { try replacement.write(to: owner, options: .atomic) }
                })
            XCTFail("Published after losing the source lease")
        } catch StoreMigration.Failure.sourceChanged {}
        XCTAssertEqual(try Data(contentsOf: owner), replacement)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        try await StoreMigration.run(from: source, to: destination, convert: convertDatabase,
            readProvenance: { try readProvenance(at: $0) }, checkpoint: { _ in })
        XCTAssertNotNil(try readProvenance(at: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testCancellationBeforePublicationPreservesSourceAndAllowsRetry() async throws {
        let directory = try persistenceDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Original.sqlite")
        let destination = directory.appendingPathComponent("Migrated.sqlite")
        try writeDatabase(at: source, provenance: Data("original".utf8))
        let original = try Data(contentsOf: source)

        // Cancel the migration task itself. A throwing callback would bypass its cancellation check.
        let migration = Task { @MainActor in
            try await StoreMigration.run(from: source, to: destination, convert: convertDatabase,
                readProvenance: { try readProvenance(at: $0) }, checkpoint: { phase in
                    if case .beforePublish = phase { withUnsafeCurrentTask { $0?.cancel() } }
                })
        }
        do {
            try await migration.value
            XCTFail("Published a cancelled migration")
        } catch is CancellationError {}

        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try await StoreMigration.run(from: source, to: destination, convert: convertDatabase,
            readProvenance: { try readProvenance(at: $0) }, checkpoint: { _ in })
        XCTAssertNotNil(try readProvenance(at: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let archive = source.appendingPathExtension("retired").appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: archive), original)
    }
}

// The framework integration suite exercises V1 conversion. Here the converter only needs
// to commit the supplied receipt so the file handoff can verify it after reopening.
@MainActor private func convertDatabase(_ snapshot: URL, _ staged: URL, _ receipt: Data) throws {
    XCTAssertEqual(try readProvenance(at: snapshot), Data("original".utf8))
    try writeDatabase(at: staged, provenance: receipt)
}
