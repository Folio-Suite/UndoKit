// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryInlineFamilyTests: XCTestCase {
    func testFreshUndoAndRedoRoundTripExactPayloadFamilies() async throws {
        try await verifyRoundTrip(interruptFinalization: false)
    }

    #if DEBUG
    func testObservedMemberFamiliesSurviveInterruptedFinalizationAndFreshInverse() async throws {
        try await verifyRoundTrip(interruptFinalization: true)
    }
    #endif

    private func verifyRoundTrip(interruptFinalization: Bool) async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let scope = UUID(), working = UUID()
        let first = EchoFamilies()
        var engine = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
                                                   mode: .create, host: first)
        let input = HistoryPayload(family: "\u{FEFF}input\u{0}e\u{301}", data: Data([9]))
        let request = HistoryCommand(fingerprint: Data([1]), payload: input)
        let result: HistoryResult
        #if DEBUG
        if interruptFinalization {
            result = await engine.submitWithInjectedFinalizationFailure(request)
            guard case .failure(let failure) = result else {
                XCTFail("Expected interrupted save")
                return
            }
            XCTAssertEqual(failure.disposition, .suspended)
        } else { result = await engine.submit(request) }
        #else
        result = await engine.submit(request)
        #endif
        if !interruptFinalization {
            guard case .accepted = result else {
                XCTFail("Expected accepted outcome")
                return
            }
        }
        XCTAssertEqual(first.families, [Data(input.family.utf8)])
        try await engine.close()

        let reopened = EchoFamilies()
        engine = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
                                              mode: .existing, host: reopened)
        XCTAssertFalse(engine.snapshot.isSuspended)
        guard case .accepted(let replay) = await engine.submit(request) else {
            XCTFail("Expected original receipt")
            return
        }
        XCTAssertEqual(replay.token.command, request.id)
        XCTAssertTrue(reopened.families.isEmpty)
        guard case .accepted = await engine.undo() else {
            XCTFail("Expected Undo")
            return
        }
        guard case .accepted = await engine.redo() else {
            XCTFail("Expected Redo")
            return
        }
        XCTAssertEqual(reopened.families, [Data(reopened.inverse.family.utf8), Data(reopened.forward.family.utf8)])
        try await engine.close()
    }
}

@MainActor private final class EchoFamilies: HistoryHost {
    let inverse = HistoryPayload(family: "\u{FEFF}undo\u{0}🍎", version: 2, data: Data([8, 1]))
    let forward = HistoryPayload(family: "\u{FEFF}redo\u{0}e\u{301}", version: 3, data: Data([9, 0]))
    var families: [Data] = []

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        families += delivery.members.map { Data($0.payload.family.utf8) }
        return .accepted(delivery.members.map { HistoryEffect(memberID: $0.id, undo: inverse, redo: forward) })
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome { .unresolved }
}
