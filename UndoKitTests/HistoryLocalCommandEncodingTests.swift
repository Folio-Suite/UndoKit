// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryLocalCommandEncodingTests: XCTestCase {
    private nonisolated static func fingerprint(_ values: [DomainBox]) -> Data {
        Data(values.map { String($0.value) }.joined(separator: ",").utf8)
    }

    private func failingCommandCodec() -> HistoryCodec<DomainBox> {
        HistoryCodec(
            identifier: "domain.integer.fails-on-two", configuration: Data("test-v1".utf8),
            encode: { value in
                guard value.value != 2 else { throw CocoaError(.coderInvalidValue) }
                return Data(String(value.value).utf8)
            },
            decode: { bytes in
                guard let string = String(bytes: bytes, encoding: .utf8), let value = Int(string) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                return DomainBox(value)
            })
    }

    private func operation(_ host: TypedCounter) throws -> HistoryLocalOperation<TypedCounter> {
        try HistoryLocalOperation(
            operation: "local.encode.actor", commandCodec: failingCommandCodec(), effectCodec: versionedCodec(1),
            handler: host, fingerprint: Self.fingerprint)
    }

    private func open(_ directory: URL, operations: [AnyHistoryOperation]) async -> (HistorySessions, HistorySession) {
        let owners = HistorySessions()
        let session = await owners.open(
            configuration: HistorySessionConfiguration(
                historyURL: directory.appendingPathComponent("History.sqlite"),
                scope: UUID(), workingIdentity: UUID(), mode: .create),
            lease: TypedTestLease(), operations: operations)
        return (owners, session)
    }

    func testActorGroupEncodingFailureDoesNotDeliverPrefixAndAllowsFreshSubmission() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = TypedCounter()
        let operation = try operation(host)
        let (owners, session) = await open(directory, operations: [operation.erased])
        let commands = try session.localCommands(for: operation)

        guard case .unexecuted(let failure) = await host.submitGroup(
            [DomainBox(1), DomainBox(2)], using: commands) else {
            XCTFail("A partially encoded actor-local command group was delivered")
            return
        }
        XCTAssertEqual(failure.cause, .invalidInput)
        XCTAssertEqual(failure.stage, .admission)
        let countAfterFailure = await host.applicationCount
        let valueAfterFailure = await host.currentValue
        XCTAssertEqual(countAfterFailure, 0)
        XCTAssertEqual(valueAfterFailure, 0)

        guard case .accepted = await host.submit(DomainBox(3), using: commands) else {
            XCTFail("A later valid actor-local command was not accepted")
            return
        }
        let acceptedValue = await host.currentValue
        let applicationCount = await host.applicationCount
        XCTAssertEqual(acceptedValue, 3)
        XCTAssertEqual(applicationCount, 1)
        await owners.closeAll()
    }

    func testMainActorGroupEncodingFailureDoesNotDeliverPrefixAndAllowsFreshSubmission() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = MainActorTypedCounter()
        let operation = try HistoryLocalOperation(
            operation: "local.encode.main", commandCodec: failingCommandCodec(), effectCodec: versionedCodec(1),
            handler: host, fingerprint: Self.fingerprint)
        let (owners, session) = await open(directory, operations: [operation.erased])
        let commands = try session.localCommands(for: operation)

        guard case .unexecuted(let failure) = await host.submitGroup(
            [DomainBox(1), DomainBox(2)], using: commands) else {
            XCTFail("A partially encoded main-actor command group was delivered")
            return
        }
        XCTAssertEqual(failure.cause, .invalidInput)
        XCTAssertEqual(failure.stage, .admission)
        XCTAssertEqual(host.currentValue, 0)

        guard case .accepted = await host.submit(DomainBox(3), using: commands) else {
            XCTFail("A later valid main-actor command was not accepted")
            return
        }
        XCTAssertEqual(host.currentValue, 3)
        await owners.closeAll()
    }

    // Capture is synchronous and can fail after admission but before encoding starts.
    func testFailedCaptureReleasesTheOnlyQueueSlotWithoutSubmittingAPrefix() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = SessionTestHost()
        let operation = try HistoryOperation<Int>(
            operation: "capture", commandCodec: .json(), effectCodec: .json(), handler: host,
            fingerprint: { try JSONEncoder().encode($0) },
            capture: { value in
                guard value >= 0 else { throw CocoaError(.coderInvalidValue) }
                return value
            })
        let owners = HistorySessions()
        let configuration = HistorySessionConfiguration(historyURL: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, limits: HistoryLimits(maxQueueDepth: 1))
        let session = await owners.open(configuration: configuration, lease: SessionTestLease(),
            operations: [operation.erased])
        let commands = try session.commands(for: operation)
        guard case .unexecuted(let failure) = await commands.submitGroup([1, -1]) else {
            XCTFail("Accepted a group whose second member could not be captured")
            return
        }
        XCTAssertEqual(failure.cause, .invalidInput)
        XCTAssertEqual(failure.stage, .admission)
        assertAccepted(await commands.submit(3))
        let delivered = await host.delivered()
        XCTAssertEqual(delivered, [3])
        XCTAssertEqual(try session.advanced.historyPage(limit: 2).map(\.memberCount), [1])
        await owners.closeAll()
    }
}
