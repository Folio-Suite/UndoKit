// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

extension HistoryApplicationSessionTests {
    func testCloseRequestedDuringHostOpeningNeverRestoresReadiness() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let operation = try sessionTestOperation(SessionTestHost())
        lease.waitOnOpen = true
        let opening = Task { @MainActor in
            await owners.open(documentURL: directory, mode: .create, lease: lease) {
                HistorySessionSetup(configuration: applicationConfig(directory), operations: [operation.erased])
            }
        }
        await waitForHistoryTestState("host opening") { lease.openingWaiter != nil }
        let session = try XCTUnwrap(owners.session(for: directory))
        XCTAssertTrue(session.snapshot.hasPending)
        final class Owner { var phases: [HistorySessionPhase] = [] }
        let observer = Owner()
        let attachment = try session.attach(owner: observer, statusDidChange: { $0.phases.append($1.phase) })
        let closing = Task { @MainActor in await session.close() }
        await waitForHistoryTestState("session closure to begin") { session.status.phase == .closing }
        lease.finishOpening()
        _ = await opening.value
        await closing.value
        XCTAssertEqual(session.status.phase, .closed)
        XCTAssertFalse(observer.phases.contains(.ready))
        XCTAssertEqual(lease.closes, 1)
        attachment.disconnect()
    }

    // The host must return before the queue can drain. Waiting for that same queue here would deadlock.
    func testHostCallbackCannotAwaitItsOwnSubmissionOrCloseItsOwner() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let host = SessionMainHost()
        let operation = try HistoryOperation(
            operation: "session.main", commandCodec: HistoryCodec<Int>.json(),
            effectCodec: HistoryCodec<Int>.json(), handler: host, fingerprint: { try JSONEncoder().encode($0) })
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let commands = try session.commands(for: operation)
        host.beforeApply = {
            guard case .unexecuted(let failure) = await commands.submit(99) else { return XCTFail("Reentry admitted") }
            XCTAssertEqual(failure.cause, .busy)
            await session.close()
        }
        assertAccepted(await commands.submit(1))
        XCTAssertEqual(session.status.phase, .ready)
        assertAccepted(await commands.submit(2))
        await session.close()
    }

    func testHostLeaseCloseCannotAwaitItsOwnOwnerClosure() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let operation = try sessionTestOperation(SessionTestHost())
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: lease, operations: [operation.erased])
        lease.onClose = { [weak session] in await session?.close() }
        await session.close()
        XCTAssertEqual(session.status.phase, .closed)
        XCTAssertEqual(lease.closes, 1)
    }

    func testCloseAllFencesNewAcquisitionsAndRefusalsDoNotPolluteDocumentLookup() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let operation = try sessionTestOperation(SessionTestHost())
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: lease, operations: [operation.erased])
        let closingEntered = expectation(description: "Host close entered")
        var releaseClose: CheckedContinuation<Void, Never>?
        lease.onClose = {
            closingEntered.fulfill()
            await withCheckedContinuation { releaseClose = $0 }
            await owners.closeAll()  // Reentry must not wait on the enclosing closeAll.
        }
        let closing = Task { @MainActor in await owners.closeAll() }
        await fulfillment(of: [closingEntered])
        let incomingLease = SessionTestLease()
        let nextConfig = applicationConfig(directory.appendingPathComponent("Other"))
        let refusal = await owners.open(configuration: nextConfig, lease: incomingLease, operations: [operation.erased])
        XCTAssertEqual(refusal.status.issue?.cause, .busy)
        XCTAssertEqual(incomingLease.opens, 0)
        XCTAssertIdentical(owners.session(for: session.documentURL), session)
        XCTAssertNil(owners.session(for: refusal.documentURL))
        let documents = [session.documentURL, refusal.documentURL].sorted { $0.path < $1.path }
        XCTAssertEqual(owners.entries.map(\.documentURL), documents)
        // A second, independent caller must wait, while the lease callback above may reenter.
        let started = XCTestExpectation(description: "Second closeAll entered")
        let second = Task { @MainActor in
            started.fulfill()
            await owners.closeAll()
            return session.status.phase
        }
        _ = await waitForHistoryTestSignal(started)
        releaseClose?.resume()
        let phase = await second.value
        XCTAssertEqual(phase, .closed)
        XCTAssertEqual(lease.closes, 1)
        await closing.value
        XCTAssertEqual(session.status.phase, .closed)
        await refusal.close()
    }

    // The configuring lease must not wait on its own open through either public lookup route.
    func testReentrantOpensCannotReplaceTheConfiguringDocumentOwner() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let lease = SessionTestLease()
        let operation = try sessionTestOperation(SessionTestHost())
        let configuration = applicationConfig(directory)
        let setup = HistorySessionSetup(configuration: configuration, operations: [operation.erased])
        let session = await owners.open(configuration: configuration, lease: lease, operations: setup.operations)
        let shared = await owners.open(documentURL: configuration.historyURL, mode: .create, lease: lease) {
            let samePath = await owners.open(documentURL: configuration.historyURL, mode: .create, lease: lease) {
                XCTFail("A nested open reached configuration")
                return setup
            }
            XCTAssertEqual(samePath.status.issue?.cause, .identityConflict)
            let sameScope = await owners.open(configuration: configuration, lease: lease, operations: setup.operations)
            XCTAssertEqual(sameScope.status.issue?.cause, .identityConflict)
            return setup
        }
        XCTAssertIdentical(shared, session)
        let conflicting = await owners.open(documentURL: configuration.historyURL, mode: .create, lease: lease) {
            HistorySessionSetup(configuration: applicationConfig(directory), operations: setup.operations)
        }
        XCTAssertEqual(conflicting.status.issue?.cause, .identityConflict)
        XCTAssertIdentical(owners.session(for: configuration.historyURL), session)
        XCTAssertEqual(lease.opens, 1)
        await owners.closeAll()
        XCTAssertEqual(lease.closes, 1)
    }

    func testConflictingDeclarationsAndDuplicateScopeCannotDisplaceTheRegisteredOwner() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let operation = try sessionTestOperation(SessionTestHost())
        let configuration = applicationConfig(directory)
        let duplicate = await owners.open(configuration: configuration, lease: SessionTestLease(),
            operations: [operation.erased, operation.erased])
        XCTAssertEqual(duplicate.status.issue?.cause, .identityConflict)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configuration.historyURL.path))
        await duplicate.close()

        let session = await owners.open(configuration: configuration, lease: SessionTestLease(),
            operations: [operation.erased])
        let alias = directory.appendingPathComponent("OtherDocument")
        let collision = await owners.open(documentURL: alias, mode: .create, lease: SessionTestLease()) {
            HistorySessionSetup(configuration: configuration, operations: [operation.erased])
        }
        XCTAssertEqual(collision.status.issue?.cause, .identityConflict)
        await collision.close()
        XCTAssertIdentical(owners.session(scope: configuration.scope,
            workingIdentity: configuration.workingIdentity), session)
        assertAccepted(await (try session.commands(for: operation)).submit(1))
        await owners.closeAll()
    }
}
