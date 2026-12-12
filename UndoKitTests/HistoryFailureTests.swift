// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor private final class UnresolvedFailureHost: HistoryHost {
    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        .failure(HistoryFailure(.hostProtocol, stage: .delivery, disposition: .suspended))
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome { .unresolved }
}

@MainActor final class HistoryFailureTests: XCTestCase {
    func testNonusableHostFailureStaysSuspendedAcrossReopen() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appendingPathComponent("History.sqlite")
        let scope = UUID()
        let workingID = UUID()
        let host = UnresolvedFailureHost()
        let engine = try await HistoryEngine.open(at: store, scope: scope,
                                                   workingIdentity: workingID, mode: .create, host: host)
        let command = HistoryCommand(fingerprint: Data("unresolved".utf8),
                                     payload: HistoryPayload(family: "test", data: Data("value".utf8)))
        guard case .failure(let failure) = await engine.submit(command) else {
            XCTFail("Nonusable host failure was not returned")
            return
        }
        XCTAssertEqual(failure.disposition, .suspended)
        XCTAssertTrue(engine.snapshot.isSuspended)
        try await engine.close()

        let reopened = try await HistoryEngine.open(at: store, scope: scope,
                                                    workingIdentity: workingID, mode: .existing, host: host)
        XCTAssertTrue(reopened.snapshot.isSuspended)
        try await reopened.close()
    }
}

@MainActor private final class CancelledDeliveryHost: HistoryHost {
    var deliveries = 0
    let failure = HistoryFailure(.compatibility, stage: .delivery, disposition: .usable)

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        if deliveries == 1 {
            return .accepted(delivery.members.map {
                HistoryEffect(memberID: $0.id, undo: $0.payload, redo: $0.payload)
            })
        }
        return .failure(failure)
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome { .unresolved }
}

extension HistoryFailureTests {
    func testTerminalCancellationKeepsRetryIdentityAfterReopening() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let scope = UUID()
        let working = UUID()
        let host = CancelledDeliveryHost()
        let engine = try await HistoryEngine.open(
            at: url, scope: scope, workingIdentity: working, mode: .create, host: host)
        let input = HistoryPayload(family: "test", data: Data([1]))
        let seed = HistoryCommand(fingerprint: Data([88]), payload: input)
        guard case .accepted = await engine.submit(seed) else {
            XCTFail("Expected an eligible Undo Group")
            return
        }
        let display = HistoryPayload(family: "title", data: Data(repeating: 42, count: 4096))
        let commands = (0..<8).map { HistoryCommand(fingerprint: Data([$0]), payload: input, presentation: display) }
        for command in commands {
            let result = await engine.submit(command)
            XCTAssertEqual(result, .failure(host.failure))
        }
        try await engine.close()
        let reopened = try await HistoryEngine.open(
            at: url, scope: scope, workingIdentity: working, mode: .existing, host: host)
        for command in commands {
            let retry = await reopened.submit(command)
            XCTAssertEqual(retry, .failure(host.failure))
            let conflict = HistoryCommand(id: command.id, fingerprint: Data([99]), payload: input)
            guard case .failure(let failure) = await reopened.submit(conflict) else {
                XCTFail("A changed fingerprint must conflict")
                return
            }
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        XCTAssertEqual(host.deliveries, commands.count + 1)
        XCTAssertTrue(reopened.snapshot.canUndo)
        try await reopened.close()
    }
}
