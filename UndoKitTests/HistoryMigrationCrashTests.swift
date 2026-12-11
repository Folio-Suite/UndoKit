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
    private static let job = "UNDOKIT_MIGRATION_XCTEST_JOB"
    private static let dir = "UNDOKIT_MIGRATION_XCTEST_ROOT"

    func testProcessDeathPreservesTheArchiveAndAllowsRetry() async throws {
        let environment = ProcessInfo.processInfo.environment
        if let job = environment[Self.job], let directory = environment[Self.dir] {
            try await child(job, root: URL(fileURLWithPath: directory, isDirectory: true))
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
            try await run(phase, root: dir, expected: Int32(status))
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
            try await run("complete", root: dir, expected: 0)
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
            try await run("complete", root: dir, expected: 0)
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
        try await run("verify", root: copy, expected: 0)
    }

    private func run(_ phase: String, root: URL, expected: Int32) async throws {
        let job = Process()
        let bundle = Bundle(for: Self.self).bundleURL
        let host = try XCTUnwrap(Bundle.main.executableURL)
        let products = bundle.deletingLastPathComponent().path
        // Use this XCTest installation directly. Passing through /usr/bin/xcrun
        // can strip the framework search paths needed by a native test bundle.
        XCTAssertEqual(host.lastPathComponent, "xctest")
        job.executableURL = host
        job.arguments = [
            "-XCTest", "UndoKitTests.HistoryMigrationCrashTests/testProcessDeathPreservesTheArchiveAndAllowsRetry",
            bundle.path,
        ]
        // Each child is an independent XCTest run. It cannot join the parent's
        // testmanager session or inherit its injected libraries and configuration.
        let inheritedKeys = ["PATH", "HOME", "TMPDIR", "LANG", "DEVELOPER_DIR"]
        var env = ProcessInfo.processInfo.environment.filter { inheritedKeys.contains($0.key) }
        env["DYLD_FRAMEWORK_PATH"] = products
        env["DYLD_LIBRARY_PATH"] = products
        env[Self.job] = phase
        env[Self.dir] = root.path
        job.environment = env
        let log = root.appendingPathComponent("child-" + UUID().uuidString + ".log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let stream = try FileHandle(forWritingTo: log)
        defer { try? stream.close() }
        job.standardOutput = stream
        job.standardError = stream
        try job.run()
        try await awaitExit(job, phase: phase, log: log)
        try stream.synchronize()
        guard job.terminationReason == .exit, job.terminationStatus == expected else {
            let output = try String(contentsOf: log, encoding: .utf8)
            throw Migration020Fixture.FixtureError(
                "Migration \(phase) exited \(job.terminationStatus), expected \(expected): \(output.suffix(3000))")
        }
    }

    private func awaitExit(_ job: Process, phase: String, log: URL) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while job.isRunning && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard job.isRunning else { return }
        kill(job.processIdentifier, SIGKILL)
        let killDeadline = clock.now + .seconds(2)
        while job.isRunning && clock.now < killDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let output = try String(contentsOf: log, encoding: .utf8)
        throw Migration020Fixture.FixtureError("Timed out in migration child \(phase): \(output.suffix(3000))")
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
