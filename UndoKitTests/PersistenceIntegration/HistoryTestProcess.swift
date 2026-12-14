// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if os(macOS)
import CoreData
import Darwin
import Foundation
import XCTest

@MainActor struct HistoryTestProcess {
    private static let phaseKey = "UNDOKIT_XCTEST_PHASE"
    private static let rootKey = "UNDOKIT_XCTEST_ROOT"
    private static let completionKey = "UNDOKIT_XCTEST_COMPLETION"
    let testClass: XCTestCase.Type
    let selector: String

    // Install only after registration and capture. The first synchronous save
    // during submission is durable preparation, before delivery starts.
    func interruptAtPreparation(status: Int32, submit: () async -> Void) async {
        let center = NotificationCenter.default
        let observer = center.addObserver(
            forName: .NSManagedObjectContextDidSave, object: nil, queue: nil
        ) { _ in _exit(status) }
        defer { center.removeObserver(observer) }
        await submit()
        XCTFail("Writer survived the preparation save")
    }

    func runRequestedPhase(_ body: (String, URL) async throws -> Void) async throws -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let phase = environment[Self.phaseKey], let path = environment[Self.rootKey] else { return false }
        try await body(phase, URL(fileURLWithPath: path, isDirectory: true))
        if let completion = environment[Self.completionKey] {
            try Data().write(to: URL(fileURLWithPath: completion), options: .withoutOverwriting)
        }
        return true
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
        let invocation = root.appendingPathComponent("child-" + UUID().uuidString)
        // Give each child its own counters alongside the parent's profile. The deliberate
        // crash exits bypass normal profile flushing and are checked by status and readback.
        if let profile = ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"] {
            env["LLVM_PROFILE_FILE"] = URL(fileURLWithPath: profile).deletingLastPathComponent()
                .appendingPathComponent(invocation.lastPathComponent + ".profraw").path
        }
        let completion = invocation.appendingPathExtension("checked")
        if expected == 0 { env[Self.completionKey] = completion.path }
        job.environment = env
        let log = invocation.appendingPathExtension("log")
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
        // XCTest can exit successfully when a selector matches no tests.
        if expected == 0 && !FileManager.default.fileExists(atPath: completion.path) {
            let output = try String(contentsOf: log, encoding: .utf8)
            throw ChildFailure("Child \(phase) exited without completing its requested phase: \(output.suffix(3000))")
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
