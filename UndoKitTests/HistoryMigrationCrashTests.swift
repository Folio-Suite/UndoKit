// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import Darwin
import Foundation
@testable import UndoKit
import XCTest

/// Run a single XCTest in a fresh process per phase. The process exits from the
/// scoped internal checkpoint callback. The shipping API has no runtime kill switch.
@MainActor final class HistoryMigrationCrashTests: XCTestCase {
    private let process = HistoryTestProcess(testClass: HistoryMigrationCrashTests.self,
        selector: "UndoKitTests.HistoryMigrationCrashTests/testProcessDeathPreservesTheArchiveAndAllowsRetry")

    func testProcessDeathPreservesTheArchiveAndAllowsRetry() async throws {
        if let request = process.request {
            try await child(request.phase, root: request.root)
            return
        }
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for (phase, status) in [("converting", 81), ("beforePublish", 82), ("afterPublish", 83), ("retiring", 84)] {
            let dir = root.appendingPathComponent(phase, isDirectory: true)
            let legacy = dir.appendingPathComponent("legacy", isDirectory: true)
            try Migration020Checks.unpack("settled", fixtures: Migration020Checks.fixtures, to: legacy)
            let before = try Migration020Checks.originalFiles(legacy)
            XCTAssertGreaterThan(try XCTUnwrap(before["History.sqlite-wal"]).count, 0)
            let store = legacy.appendingPathComponent("History.sqlite")
            let destination = dir.appendingPathComponent("Migrated.sqlite")
            try await process.run(phase, root: dir, expected: Int32(status))
            let published = phase == "afterPublish" || phase == "retiring"
            XCTAssertEqual(FileManager.default.fileExists(atPath: destination.path), published, phase)
            for (name, bytes) in before {
                let path = legacy.appendingPathComponent(name)
                if phase == "retiring" && name == "History.sqlite" {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: path.path), phase)
                } else {
                    XCTAssertEqual(try Data(contentsOf: path), bytes, "\(phase) changed \(name)")
                }
            }
            if published {
                // Validate an untouched copy before a retry has any chance to finish incomplete work.
                try await verifyPublishedCopy(in: dir, fixture: legacy)
            }
            try await process.run("complete", root: dir, expected: 0)
            let destinationBytes = try Data(contentsOf: destination)
            for (name, bytes) in before {
                let isSQLite = [
                    "History.sqlite", "History.sqlite-shm", "History.sqlite-wal", "History.sqlite-journal",
                ].contains(name)
                let active = legacy.appendingPathComponent(name)
                if isSQLite {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: active.path), phase)
                    let archive = store.appendingPathExtension("retired").appendingPathComponent(name)
                    XCTAssertEqual(try Data(contentsOf: archive), bytes, "\(phase) lost \(name)")
                } else {
                    XCTAssertEqual(try Data(contentsOf: active), bytes, phase)
                }
            }
            try await process.run("complete", root: dir, expected: 0)
            XCTAssertEqual(try Data(contentsOf: destination), destinationBytes, phase)
            try await verifyPublishedCopy(in: dir, fixture: legacy)
        }
    }

    private func verifyPublishedCopy(in root: URL, fixture: URL) async throws {
        let copy = root.appendingPathComponent("verify-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("Migrated.sqlite"), to: copy.appendingPathComponent("Migrated.sqlite"))
        let domain = copy.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: domain, withIntermediateDirectories: true)
        for path in ["host-state.json", "retained-resource.txt", "foreign", "snapshot.json"] {
            try FileManager.default.copyItem(
                at: fixture.appendingPathComponent(path), to: domain.appendingPathComponent(path))
        }
        try await process.run("verify", root: copy, expected: 0)
    }

    private func child(_ phase: String, root: URL) async throws {
        let domain = root.appendingPathComponent("legacy", isDirectory: true)
        let source = domain.appendingPathComponent("History.sqlite")
        let dest = root.appendingPathComponent("Migrated.sqlite")
        if phase == "verify" {
            try await Migration020Checks.verifySettled(at: dest, domain: domain)
        } else if phase == "complete" {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: Migration020Fixture.working)
        } else {
            let identity = Migration020Fixture.working
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: identity) { stage in
                switch (phase, stage) {
                case ("converting", .converting): _exit(81)
                case ("beforePublish", .beforePublish): _exit(82)
                case ("afterPublish", .afterPublish): _exit(83)
                case ("retiring", .retiring): _exit(84)
                default: break
                }
            }
            XCTFail("Expected interruption at \(phase)")
        }
    }
}
#endif
