// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension HistoryOpeningCompatibilityTests {
    func testReceiptMismatchPreservesIndependentCopyForRetry() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let original = applicationConfig(directory)
        let operation = try sessionTestOperation(SessionTestHost())
        let source = await owners.open(configuration: original, lease: SessionTestLease(),
                                       operations: [operation.erased])
        guard case .accepted(let receipt) = await (try source.commands(for: operation)).submit(1) else {
            XCTFail("The source edit must establish an accepted receipt")
            return
        }
        await source.close()

        let copy = HistorySessionConfiguration(
            historyURL: directory.appendingPathComponent("Copy.sqlite"), scope: original.scope, workingIdentity: UUID(),
            mode: .independentCopy(sourceWorkingIdentity: original.workingIdentity))
        let store = try await HistoryStore.open(at: original.historyURL, workingIdentity: original.workingIdentity,
                                                mode: .existing)
        try await store.copy(to: copy.historyURL)
        try await store.close()
        let before = try artifacts(at: copy.historyURL)
        func adopt(with receipts: Set<HistoryToken>) async -> HistorySession {
            await owners.open(documentURL: copy.historyURL, mode: copy.mode, lease: SessionTestLease()) {
                HistorySessionSetup(configuration: copy, operations: [operation.erased],
                                    acceptedTokens: { _ in receipts })
            }
        }

        let refused = await adopt(with: [])
        XCTAssertEqual(refused.status.issue?.cause, .identityConflict)
        await refused.close()
        XCTAssertEqual(try artifacts(at: copy.historyURL), before)
        let accepted = await adopt(with: [receipt.token])
        XCTAssertEqual(accepted.status.phase, .ready)
        await accepted.close()
    }

    func testAlreadyOpenStoreValidatesEachReopenedScope() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let firstConfig = applicationConfig(directory)
        let operation = try sessionTestOperation(SessionTestHost())
        let first = await owners.open(configuration: firstConfig, lease: SessionTestLease(),
                                      operations: [operation.erased])
        let secondConfig = HistorySessionConfiguration(historyURL: firstConfig.historyURL, scope: UUID(),
            workingIdentity: firstConfig.workingIdentity, mode: .existing, scopeMode: .create)
        let second = await owners.open(configuration: secondConfig, lease: SessionTestLease(),
                                       operations: [operation.erased])
        assertAccepted(await (try second.commands(for: operation)).submit(2))
        await second.close()

        let reopen = applicationConfig(directory, scope: secondConfig.scope, working: firstConfig.workingIdentity,
                                       mode: .existing)
        let refused = await owners.open(documentURL: directory.appendingPathComponent("Second"), mode: .existing,
                                        lease: SessionTestLease()) {
            HistorySessionSetup(configuration: reopen, operations: [operation.erased], acceptedTokens: { _ in [] })
        }
        XCTAssertEqual(refused.status.issue?.cause, .identityConflict)
        await refused.close()
        assertAccepted(await (try first.commands(for: operation)).submit(1))
        await first.close()
    }
}
