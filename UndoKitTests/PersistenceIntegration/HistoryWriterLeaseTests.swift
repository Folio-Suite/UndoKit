// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryWriterLeaseTests: XCTestCase {
    #if DEBUG
    func testFailedDatabaseCloseKeepsTheWriterLeaseUntilClosureIsRetried() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let identity = UUID()
        let writer = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .create)

        do {
            let fail: @MainActor @Sendable () throws -> Void = { throw CocoaError(.fileWriteUnknown) }
            try await HistoryStore.beforeDatabaseClose.withValue(fail) { try await writer.close() }
            XCTFail("The injected database close should fail")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .storage)
            XCTAssertEqual(failure.disposition, .suspended)
        }

        do {
            let competing = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .existing)
            XCTFail("A second writer opened while the first database remained live")
            try await competing.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }

        try await writer.close()
        let next = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .existing)
        XCTAssertEqual(next.storeIdentity, writer.storeIdentity)
        try await writer.close()
        do {
            let competing = try await HistoryStore.open(at: url, workingIdentity: identity, mode: .existing)
            XCTFail("Repeated close released a later writer's lease")
            try await competing.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        try await next.close()
    }

    func testReplacingOwnerDuringRegistrationFailurePreservesTheReplacement() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let owner = url.appendingPathExtension("owner")
        let replacement = Data("replacement owner".utf8)
        do {
            let replaceAndFail: @MainActor @Sendable () throws -> Void = {
                try replacement.write(to: owner, options: .atomic)
                throw CocoaError(.fileWriteUnknown)
            }
            let opened = try await HistoryStore.$beforeInitialRegistrationSave.withValue(replaceAndFail) {
                try await HistoryStore.open(at: url, workingIdentity: UUID(), mode: .create)
            }
            XCTFail("Registration should fail")
            try await opened.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .storage)
            XCTAssertEqual(failure.disposition, .suspended)
        }
        XCTAssertEqual(try Data(contentsOf: owner), replacement)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
    #endif

    func testOwnerReplacementAfterPublicationCannotRetireTheSource() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("settled", isDirectory: true)
        try Migration020Checks.unpack("settled", fixtures: Migration020Checks.fixtures, to: directory)
        let source = directory.appendingPathComponent("History.sqlite")
        let dest = root.appendingPathComponent("Migrated.sqlite")
        let owner = source.appendingPathExtension("owner")
        let originals = try Migration020Checks.originalFiles(directory)
        let replacement = Data("replacement owner".utf8)
        let identity = Migration020Fixture.working

        do {
            try await HistoryStore.migrate(from: source, to: dest, workingIdentity: identity) { stage in
                if case .afterPublish = stage { try replacement.write(to: owner, options: .atomic) }
            }
            XCTFail("Retired the source under an obsolete lease")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .busy)
        }
        var expected = originals
        expected[owner.lastPathComponent] = replacement
        XCTAssertEqual(try Migration020Checks.originalFiles(directory), expected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathExtension("retired").path))

        try await HistoryStore.migrate(from: source, to: dest, workingIdentity: identity)
        try Migration020Checks.assertOriginalsRetired(expected, source: source)
        try await Migration020Checks.verifySettled(at: dest, domain: directory)
    }
}
