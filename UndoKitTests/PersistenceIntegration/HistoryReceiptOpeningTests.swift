// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension HistoryOpeningCompatibilityTests {
    func testExistingDocumentRejectsHistoryCreationInSetup() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let configuration = applicationConfig(directory.appendingPathComponent("MissingHistory"))
        let operation = try sessionTestOperation(SessionTestHost())

        let session = await owners.open(documentURL: directory, mode: .existing, lease: lease) {
            HistorySessionSetup(configuration: configuration, operations: [operation.erased])
        }

        XCTAssertEqual(session.status.phase, .blocked)
        XCTAssertEqual(session.status.issue?.cause, .invalidInput)
        let parent = configuration.historyURL.deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
        XCTAssertEqual(lease.opens, 1)
        XCTAssertEqual(lease.closes, 0)
        await session.close()
        XCTAssertEqual(lease.closes, 1)
    }

    func testLiveOwnerDoesNotMaskIncompleteAtomicCallbacks() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let config = applicationConfig(directory)
        let operations = [try sessionTestOperation(SessionTestHost()).erased]
        let session = await owners.open(documentURL: directory, mode: .create, lease: lease) {
            HistorySessionSetup(configuration: config, operations: operations)
        }
        let conflict = await owners.open(documentURL: directory, mode: .create, lease: lease) {
            HistorySessionSetup(configuration: config, operations: operations,
                                atomicOutcomeLookup: { _ in .unresolved })
        }
        XCTAssertEqual(conflict.status.issue?.cause, .invalidInput)
        XCTAssertEqual(session.status.phase, .ready)
        await session.close()
    }

    func testIncompleteMixedFamilyCallbacksNeverCreateHistory() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let operations = try [
            sessionTestOperation(SessionTestHost(), family: "opening.first").erased,
            sessionTestOperation(SessionTestHost(), family: "opening.second").erased,
        ]
        let executor: HistoryHostRegistry.AtomicGroupExecutor = { _ in .rejected }
        let lookup: HistoryHostRegistry.AtomicOutcomeLookup = { _ in .unresolved }

        for missingLookup in [true, false] {
            let document = directory.appendingPathComponent(UUID().uuidString)
            let configuration = applicationConfig(document.appendingPathComponent("History"))
            let lease = SessionTestLease()
            let session = await owners.open(documentURL: document, mode: .create, lease: lease) {
                HistorySessionSetup(configuration: configuration, operations: operations,
                    atomicGroupExecutor: missingLookup ? executor : nil,
                    atomicOutcomeLookup: missingLookup ? nil : lookup)
            }

            XCTAssertEqual(session.status.phase, .blocked)
            XCTAssertEqual(session.status.issue?.cause, .invalidInput)
            XCTAssertFalse(FileManager.default.fileExists(atPath: document.path))
            await session.close()
            XCTAssertEqual(lease.closes, 1)
        }
    }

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
        XCTAssertTrue(accepted.status.canUndo)
        await accepted.close()

        let reopen = HistorySessionConfiguration(historyURL: copy.historyURL, scope: copy.scope,
            workingIdentity: copy.workingIdentity, mode: .existing)
        let reopened = await owners.open(documentURL: copy.historyURL, mode: .existing, lease: SessionTestLease()) {
            HistorySessionSetup(configuration: reopen, operations: [operation.erased],
                                acceptedTokens: { _ in [receipt.token] })
        }
        XCTAssertEqual(reopened.status.phase, .ready)
        XCTAssertTrue(reopened.status.canUndo)
        await reopened.close()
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
