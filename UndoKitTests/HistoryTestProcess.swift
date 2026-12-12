// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import Darwin
import Foundation
import XCTest

@MainActor struct HistoryTestProcess {
    private static let phaseKey = "UNDOKIT_XCTEST_PHASE"
    private static let rootKey = "UNDOKIT_XCTEST_ROOT"
    let testClass: XCTestCase.Type
    let selector: String

    var request: (phase: String, root: URL)? {
        let environment = ProcessInfo.processInfo.environment
        guard let phase = environment[Self.phaseKey], let path = environment[Self.rootKey] else { return nil }
        return (phase, URL(fileURLWithPath: path, isDirectory: true))
    }

    private struct ChildFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    func run(_ phase: String, root: URL, expected: Int32) async throws {
        let job = Process()
        let bundle = Bundle(for: testClass).bundleURL
        let host = try XCTUnwrap(Bundle.main.executableURL)
        let products = bundle.deletingLastPathComponent().path
        // Use this XCTest installation directly. Passing through /usr/bin/xcrun
        // can strip the framework search paths needed by a native test bundle.
        XCTAssertEqual(host.lastPathComponent, "xctest")
        job.executableURL = host
        job.arguments = [
            "-XCTest", selector,
            bundle.path,
        ]
        // Each child is an independent XCTest run. It cannot join the parent's
        // testmanager session or inherit its injected libraries and configuration.
        let inheritedKeys = ["PATH", "HOME", "TMPDIR", "LANG", "DEVELOPER_DIR"]
        var env = ProcessInfo.processInfo.environment.filter { inheritedKeys.contains($0.key) }
        env["DYLD_FRAMEWORK_PATH"] = products
        env["DYLD_LIBRARY_PATH"] = products
        env[Self.phaseKey] = phase
        env[Self.rootKey] = root.path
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
            throw ChildFailure(
                "Child \(phase) exited \(job.terminationStatus), expected \(expected): \(output.suffix(3000))")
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
        throw ChildFailure("Timed out in child \(phase): \(output.suffix(3000))")
    }
}
#endif
