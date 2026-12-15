// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryFamilyMetadataTests: XCTestCase {
    // A leading byte order mark, combining accent and embedded NUL expose lossy conversions of family identifiers.
    func testPrunedHistoryReopensCheckpointAndPresentationWithExactFamilyBytes() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.sqlite")
        let working = UUID(), scope = UUID()
        let host = try CounterHost(url: directory.appendingPathComponent("host.json"))
        let limits = HistoryLimits(maxUndoGroups: 1)
        let presentation = HistoryPayload(family: "\u{FEFF}e\u{301}\u{0}label", version: 2, data: Data([0, 1, 2]))
        let baseline = HistoryPayload(family: "\u{FEFF}state\u{0}🍎", version: 3, data: Data([0, 3, 4]))
        var engine = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
                                                   mode: .create, host: host, limits: limits)
        _ = await engine.submit(HistoryCommand(fingerprint: Data([1]), payload: payload(1)))
        let tip = HistoryCommand(fingerprint: Data([2]), payload: payload(2), presentation: presentation)
        guard case .accepted = await engine.submit(tip) else {
            XCTFail("Expected retained tip")
            return
        }
        let checkpoint = try engine.createCheckpoint(name: "Tip", state: baseline)
        let pruned = try engine.consolidateHistory(through: checkpoint.id,
                                                   policy: HistoryRetentionPolicy(targetDetailedGroups: 0))
        XCTAssertEqual(pruned.removedGroups, 1)
        try await engine.close()

        engine = try await HistoryEngine.open(at: url, scope: scope, workingIdentity: working,
                                              mode: .existing, host: host, limits: limits)
        let state = try XCTUnwrap(engine.checkpoint(id: checkpoint.id)).state
        let label = try XCTUnwrap(engine.presentation(forGroup: tip.id))
        XCTAssertEqual(Data(state.family.utf8), Data(baseline.family.utf8))
        XCTAssertEqual(Data(label.family.utf8), Data(presentation.family.utf8))
        XCTAssertEqual(state, baseline)
        XCTAssertEqual(label, presentation)

        let savedCheckpoint = try XCTUnwrap(engine.context.fetch(HistoryCheckpointRecord.fetchRequest()).first)
        let savedTip = try XCTUnwrap(engine.context.fetch(HistoryOperationRecord.fetchRequest()).first)
        savedCheckpoint.state = Data([0, 4, 3])
        savedTip.presentationPayload = Data([0, 2, 1])
        try engine.context.save()
        XCTAssertThrowsError(try engine.checkpoint(id: checkpoint.id))
        XCTAssertThrowsError(try engine.presentation(forGroup: tip.id))
        savedCheckpoint.state = baseline.data
        savedTip.presentationPayload = presentation.data
        savedCheckpoint.family = Data([0xFF])
        savedTip.presentationFamily = Data([0xFF])
        try engine.context.save()
        XCTAssertThrowsError(try engine.checkpoint(id: checkpoint.id))
        XCTAssertThrowsError(try engine.presentation(forGroup: tip.id))
        try await engine.close()
    }
}
