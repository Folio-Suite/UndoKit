// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation
import SQLite3
@testable import UndoKit
import XCTest

@MainActor final class HistoryMigrationTests: XCTestCase {
    private typealias Fixture = Migration020Fixture
    private typealias Check = Migration020Checks

    func testPublishedSettledStoreRetiresOriginalsAndPreservesBothScopesAndExactReceipts() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let dir = source.deletingLastPathComponent()
        let originals = try Check.originalFiles(dir)
        XCTAssertGreaterThan(try XCTUnwrap(originals["History.sqlite-wal"]).count, 0)
        do {
            let old = try await HistoryStore.open(at: source, workingIdentity: Fixture.working, mode: .existing)
            XCTFail("Implicitly opened release 0.2.0")
            try? await old.close()
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .migrationRequired) }
        XCTAssertEqual(try Check.originalFiles(dir), originals)
        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
        try assertOriginalsRetired(originals, source: source)
        try MigrationDatabaseLayout.verify(at: dest)
        let published = try Data(contentsOf: dest)
        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
        XCTAssertEqual(try Data(contentsOf: dest), published)
        try assertOriginalsRetired(originals, source: source)
        // After adoption, ordinary reopening and grouped Undo/Redo use the new store alone.
        try FileManager.default.removeItem(at: source.appendingPathExtension("retired"))
        try await Check.verifySettled(at: dest, domain: dir)
    }

    func testPublishedPendingOffAndCancelledReceiptsRecoverWithoutRedelivery() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for profile in [
            "prepared", "cancelled", "deliveryStarted", "unresolved", "acceptancePending", "rejectionPending",
            "offPending", "offSettled",
        ] {
            let (source, dest) = try locations(root, profile)
            let dir = source.deletingLastPathComponent()
            let originals = try Check.originalFiles(dir)
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
            try assertOriginalsRetired(originals, source: source)
            try await Check.verifyPending(profile, at: dest, domain: dir)
        }
    }

    func testWrongIdentityExistingDestinationAndConcurrentWriterPreserveOriginals() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let before = try Check.originalFiles(root)
        await expectRefusal(source, dest, identity: UUID(), cause: .identityConflict)
        XCTAssertEqual(try Check.originalFiles(root), before)
        let owner = Darwin.open(source.appendingPathExtension("owner").path, O_RDONLY)
        guard owner >= 0 else {
            XCTFail("Missing published store lock")
            return
        }
        let acquired = flock(owner, LOCK_EX | LOCK_NB)
        if acquired == 0 {
            await expectRefusal(source, dest, cause: .busy)
        } else {
            XCTFail("Could not take source writer lease")
        }
        Darwin.close(owner)
        XCTAssertEqual(try Check.originalFiles(root), before)
        for suffix in ["", "-wal", "-journal", "-shm"] {
            let existing = URL(fileURLWithPath: dest.path + suffix)
            try Data("belongs to another writer".utf8).write(to: existing)
            let withDestination = try Check.originalFiles(root)
            await expectRefusal(source, dest, cause: .identityConflict)
            XCTAssertEqual(try Check.originalFiles(root), withDestination)
            try FileManager.default.removeItem(at: existing)
        }
        await expectRefusal(source, source, cause: .invalidInput)
        XCTAssertEqual(try Check.originalFiles(root), before)
    }

    func testOwnerlessOriginalCannotRetireUnderANewWritersLease() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let owner = source.appendingPathExtension("owner")
        try FileManager.default.removeItem(at: owner)
        let originals = try Check.originalFiles(root)
        await expectRefusal(source, dest, identity: UUID(), cause: .identityConflict)
        XCTAssertEqual(try Check.originalFiles(root), originals)
        var descriptor: Int32 = -1
        defer { if descriptor >= 0 { Darwin.close(descriptor) } }
        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working) { stage in
                guard case .beforePublish = stage else { return }
                descriptor = Darwin.open(owner.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
                XCTAssertGreaterThanOrEqual(descriptor, 0)
                XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
            }
            XCTFail("Published after another writer acquired the new owner lease")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        var after = try Check.originalFiles(root)
        after.removeValue(forKey: "settled/History.sqlite.owner")
        XCTAssertEqual(after, originals)
        XCTAssertEqual(flock(descriptor, LOCK_UN), 0)
        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
        try await Check.verifySettled(at: dest, domain: source.deletingLastPathComponent())
    }

    func testInvalidOldMemberLinkAndUnreadableOrUnsupportedSourceNeverPublish() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, damage) in [
            (
                "missing member",
                "DELETE FROM ZHISTORYACTIONRECORD WHERE Z_PK=(SELECT min(Z_PK) FROM ZHISTORYACTIONRECORD)"
            ),
            (
                "orphan action",
                "UPDATE ZHISTORYACTIONRECORD SET ZGROUP=NULL WHERE Z_PK=(SELECT min(Z_PK) FROM ZHISTORYACTIONRECORD)"
            ),
            (
                "incorrect compensation link",
                "UPDATE ZHISTORYGROUPRECORD SET ZCOMPENSATIONGROUPID = '00000000-FFFF-0000-FFFF-000000000000' "
                    + "WHERE ZKIND = 'redo'"
            ),
            (
                "skipped retained predecessor",
                "UPDATE ZHISTORYGROUPRECORD SET ZPREVIOUSACCEPTEDSEQUENCE = 0 WHERE ZKIND = 'redo'"
            ),
            (
                "checkpoint skips a retained group",
                "UPDATE ZHISTORYCHECKPOINTRECORD SET ZLATESTACCEPTEDSEQUENCE = 0 WHERE ZLATESTACCEPTEDSEQUENCE > 0"
            ),
        ] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            let (source, dest) = try locations(folder, "settled")
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(source.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            let code = sqlite3_exec(handle, damage, nil, nil, nil)
            XCTAssertGreaterThan(sqlite3_changes(handle), 0, name)
            sqlite3_close(handle)
            XCTAssertEqual(code, SQLITE_OK)
            let before = try Check.originalFiles(folder)
            await expectRefusal(source, dest, cause: .corruptHistory)
            XCTAssertEqual(try Check.originalFiles(folder), before)
        }
        let source = root.appendingPathComponent("Future.sqlite")
        let dest = root.appendingPathComponent("Result.sqlite")
        try writeUnsupportedStore(at: source)
        var before = try Check.originalFiles(root)
        await expectRefusal(source, dest, cause: .compatibility)
        XCTAssertEqual(try Check.originalFiles(root), before)
        let broken = root.appendingPathComponent("Broken.sqlite")
        try Data("SQLite format 3\0truncated".utf8).write(to: broken)
        before = try Check.originalFiles(root)
        await expectRefusal(broken, dest)
        XCTAssertEqual(try Check.originalFiles(root), before)
    }

    func testUnrelatedFileArrivingAtPublicationIsNeverReplaced() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let original = try Check.originalFiles(source.deletingLastPathComponent())
        let sentinel = Data("belongs to someone else".utf8)
        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working) { stage in
                if case .beforePublish = stage { try sentinel.write(to: dest, options: .withoutOverwriting) }
            }
            XCTFail("Overwrote an unrelated file")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: dest), sentinel)
        for (name, bytes) in original {
            XCTAssertEqual(
                try Data(contentsOf: source.deletingLastPathComponent().appendingPathComponent(name)), bytes)
        }
        await expectRefusal(source, dest)
        XCTAssertEqual(try Data(contentsOf: dest), sentinel)
    }

    // Publishing the destination gives permission to retire only the source that produced it.
    func testChangedSourceAfterPublicationDoesNotRetireReplacementBytes() async throws {
        struct SimulatedStop: Error {}
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working) { stage in
                if case .afterPublish = stage { throw SimulatedStop() }
            }
        } catch is SimulatedStop {}
        let legacy = try Data(contentsOf: source)
        let replacement = legacy + Data("remote replacement".utf8)
        try replacement.write(to: source, options: .atomic)
        let publication = try Data(contentsOf: dest)
        await expectRefusal(source, dest)
        XCTAssertEqual(try Data(contentsOf: source), replacement)
        XCTAssertEqual(try Data(contentsOf: dest), publication)
        try legacy.write(to: source, options: .atomic)
        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
        XCTAssertEqual(
            try Data(contentsOf: source.appendingPathExtension("retired").appendingPathComponent("History.sqlite")),
            legacy)
    }

    // A journal that appears after archiving may contain another writer’s data.
    func testNewWALArrivingDuringRetirementSurvivesUntilExplicitlyResolved() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let wal = URL(fileURLWithPath: source.path + "-wal")
        let original = try Data(contentsOf: wal)
        let replacement = Data("new journal from another copy".utf8)
        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working) { stage in
                if case .retiring = stage { try replacement.write(to: wal, options: .atomic) }
            }
            XCTFail("Removed a journal arriving during retirement")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: wal), replacement)
        let archived = source.appendingPathExtension("retired").appendingPathComponent("History.sqlite-wal")
        XCTAssertEqual(try Data(contentsOf: archived), original)
        let published = try Data(contentsOf: dest)
        await expectRefusal(source, dest, cause: .identityConflict)
        XCTAssertEqual(try Data(contentsOf: wal), replacement)
        try original.write(to: wal, options: .atomic)
        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Fixture.working)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
        XCTAssertEqual(try Data(contentsOf: dest), published)
        XCTAssertEqual(try Data(contentsOf: archived), original)
    }

    func testPreexistingArchiveIsNeverReplaced() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, dest) = try locations(root, "settled")
        let archive = source.appendingPathExtension("retired")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("belongs to a previous handoff".utf8).write(to: archive.appendingPathComponent("History.sqlite"))
        let before = try Check.originalFiles(root)
        await expectRefusal(source, dest, cause: .identityConflict)
        XCTAssertEqual(try Check.originalFiles(root), before)
    }

}

extension HistoryMigrationTests {
    private func locations(_ root: URL, _ name: String) throws -> (URL, URL) {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try Check.unpack(name, fixtures: Check.fixtures, to: directory)
        return (
            directory.appendingPathComponent("History.sqlite"),
            root.appendingPathComponent("Migrated-\(name).sqlite")
        )
    }

    private func assertOriginalsRetired(
        _ files: [String: Data], source: URL,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let manager = FileManager.default
        let root = source.deletingLastPathComponent()
        for (name, data) in files {
            let original = root.appendingPathComponent(name)
            if [
                source.lastPathComponent, source.lastPathComponent + "-wal", source.lastPathComponent + "-shm",
                source.lastPathComponent + "-journal",
            ].contains(name) {
                XCTAssertFalse(manager.fileExists(atPath: original.path), file: file, line: line)
                let archive = source.appendingPathExtension("retired").appendingPathComponent(name)
                XCTAssertEqual(try Data(contentsOf: archive), data, name, file: file, line: line)
            } else {
                XCTAssertEqual(try Data(contentsOf: original), data, name, file: file, line: line)
            }
        }
    }

    private func writeUnsupportedStore(at source: URL) throws {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "UnsupportedFutureRecord"
        entity.managedObjectClassName = "NSManagedObject"
        let field = NSAttributeDescription()
        field.name = "version"
        field.attributeType = .integer64AttributeType
        entity.properties = [field]
        model.entities = [entity]
        model.versionIdentifiers = ["FutureStore"]
        let psc = NSPersistentStoreCoordinator(managedObjectModel: model)
        let addedStore = try psc.addPersistentStore(type: .sqlite, at: source)
        try psc.remove(addedStore)
    }

    private func expectRefusal(
        _ source: URL, _ dest: URL, identity: UUID? = nil, cause: HistoryFailureCause? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: identity ?? Fixture.working)
            XCTFail("Migration unexpectedly succeeded", file: file, line: line)
        } catch let failure as HistoryFailure {
            if let cause { XCTAssertEqual(failure.cause, cause, file: file, line: line) }
        } catch {
            if cause != nil { XCTFail("Unexpected error \(error)", file: file, line: line) }
        }
    }
}
