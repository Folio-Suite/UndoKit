// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import XCTest

@testable import UndoKit

@MainActor final class HistoryNativeCoordinatorTests: XCTestCase {
    func testTypedCommandSettlesLiveFieldThroughSameQueueAndRefreshesMultipleAttachments() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (first, adapter) = try await fixture.adapter()
        let (second, passive) = try await fixture.adapter()
        try adapter.change("typing")
        XCTAssertEqual(passive.value, "")
        guard case .accepted = await fixture.commands.submit("semantic") else {
            XCTFail("Submission failed")
            return
        }
        XCTAssertEqual(fixture.host.state.value, "semantic")
        XCTAssertEqual(fixture.host.state.revision, 2)
        XCTAssertEqual(adapter.value, "semantic")
        XCTAssertEqual(passive.value, "semantic")
        XCTAssertEqual(adapter.retirements.count, 1)
        first.disconnect()
        second.disconnect()
        await fixture.close()
    }
    func testRejectedNativePrerequisiteStopsSemanticAndDoesNotUndoOlderGroup() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        _ = await fixture.commands.submit("older")
        let (attachment, adapter) = try await fixture.adapter()
        try adapter.change("rejected draft")
        fixture.host.rejectNext = true
        let result = await fixture.session.undo()
        guard case .unexecuted(let failure) = result else {
            XCTFail("Dependent inverse was not explicitly unexecuted")
            return
        }
        XCTAssertEqual(failure.cause, .prerequisiteRejected)
        XCTAssertEqual(fixture.host.state.value, "older")
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertEqual(adapter.retirements.count, 0)
        XCTAssertTrue(fixture.session.status.requiresDraftDecision)
        attachment.disconnect()
        await fixture.close()
    }
    // Reserve a semantic edit before composition ends so it cannot overtake the final text from the editor.
    func testCompositionFinishesBehindReservedSemanticBarrier() async throws {
        let admitted = XCTestExpectation(description: "Semantic Command reserved a place behind composition")
        let fixture = try await NativeFieldTestFixture.open(capture: { value in
            if value == "semantic" { admitted.fulfill() }
            return value
        })
        let (attachment, adapter) = try await fixture.adapter()
        defer { attachment.disconnect() }
        try adapter.change("marked", composing: true)
        let semantic = ObservedHistoryTask("Semantic Command completed after composition finished") {
            await fixture.commands.submit("semantic")
        }
        defer { semantic.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else { return }
        XCTAssertFalse(
            fixture.session.nativeCoordinator.permitsEditing(
                attachment: attachment.id, control: UUID(), composing: false))
        XCTAssertTrue(
            fixture.session.nativeCoordinator.permitsEditing(
                attachment: attachment.id, control: adapter.control, composing: true))
        try adapter.change("finished", composing: false)
        guard case .accepted = await semantic.result() else {
            XCTFail("Dependent operation failed")
            return
        }
        XCTAssertEqual(fixture.host.state.revision, 2)
        XCTAssertEqual(fixture.host.state.value, "semantic")
        await fixture.close()
    }
    // Close must settle the pending caller even when the input method has yet to commit the marked text.
    func testClosePreservesMarkedDraftAndCompletesReservedSemanticCommand() async throws {
        let admitted = XCTestExpectation(description: "Semantic Command reserved a place behind marked input")
        let fixture = try await NativeFieldTestFixture.open(capture: { value in
            if value == "never executed" { admitted.fulfill() }
            return value
        })
        let (attachment, adapter) = try await fixture.adapter()
        defer { attachment.disconnect() }
        try adapter.change("marked", composing: true)
        let semantic = ObservedHistoryTask("Semantic Command completed during closure") {
            await fixture.commands.submit("never executed")
        }
        defer { semantic.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else { return }
        let closing = ObservedHistoryTask("Session closed around marked input") { await fixture.session.close() }
        guard await closing.result() != nil else { return }
        let result = await semantic.result()
        XCTAssertEqual(result, .unexecuted(HistoryFailure(.busy, stage: .admission, disposition: .usable)))
        XCTAssertEqual(fixture.session.status.phase, .closed)
        XCTAssertTrue(fixture.host.closed)
        XCTAssertEqual(fixture.host.state.revision, 0)
        let files = try FileManager.default.subpathsOfDirectory(atPath: fixture.root.path)
        XCTAssertTrue(files.contains(where: { $0.hasSuffix("7469746c65.json") }))
        await fixture.close()
    }
    func testAcceptedReceiptSurvivesFailedAuthoritativeRefreshAndBlocksFollowers() async throws {
        let admitted = XCTestExpectation(description: "Follower reserved a place behind the draft commit")
        let fixture = try await NativeFieldTestFixture.open(capture: { value in
            if value == "must remain unexecuted" { admitted.fulfill() }
            return value
        })
        let (attachment, adapter) = try await fixture.adapter()
        defer { attachment.disconnect() }
        try adapter.change("accepted once")
        let paused = fixture.host.pauseDelivery()
        let commit = ObservedHistoryTask("Draft commit returned its accepted receipt") { await attachment.commit() }
        defer { fixture.host.resume(); commit.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else { return }
        let follower = ObservedHistoryTask("Follower completed after failed refresh") {
            await fixture.commands.submit("must remain unexecuted")
        }
        defer { follower.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else { return }
        fixture.host.failReads = true
        fixture.host.resume()
        guard case .accepted = await commit.result() else {
            XCTFail("Accepted receipt was lost")
            return
        }
        guard case .unexecuted(let failure) = await follower.result() else {
            XCTFail("Follower was not explicitly refused")
            return
        }
        XCTAssertEqual(failure.cause, .storage)
        XCTAssertEqual(failure.stage, .admission)
        XCTAssertEqual(failure.disposition, .suspended)
        XCTAssertEqual(fixture.host.state.value, "accepted once")
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertEqual(adapter.retirements.count, 0)
        XCTAssertTrue(fixture.session.status.isEditingBlocked)
        fixture.host.failReads = false
        guard case .accepted = await attachment.retryDraft() else {
            XCTFail("Exact prepared retry failed")
            return
        }
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertEqual(adapter.retirements.count, 1)
        await fixture.close()
    }
    func testUnknownRegistrationSurvivesDetachAndBlockedCloseUntilCertification() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, _) = try await fixture.adapter()
        var target: NSObject? = NSObject()
        weak let retained = target
        fixture.session.nativeCoordinator.undoManager.registerUndo(withTarget: target!) { [kept = target!] _ in _ = kept
        }
        target = nil
        attachment.disconnect()
        await fixture.session.close()
        XCTAssertEqual(fixture.session.status.phase, .blocked)
        XCTAssertFalse(fixture.host.closed)
        XCTAssertNotNil(retained)
        try await fixture.session.nativeCoordinator.reconcileNativeRegistrations()
        XCTAssertNil(retained)
        await fixture.session.close()
        XCTAssertTrue(fixture.host.closed)
        await fixture.close()
    }
    func testFieldIdentityRefusesDifferentActualOperationEvenWithMatchingMetadata() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, _) = try await fixture.adapter()
        let other = try fixture.host.operation()
        do {
            _ = try fixture.session.commands(for: other)
            XCTFail("Conflicting handler declaration was accepted")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        attachment.disconnect()
        await fixture.close()
    }
    // Identical text can hide a revision change that invalidates the draft’s original base.
    func testEqualFieldValueDoesNotEstablishEqualAuthoritativeRevision() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, adapter) = try await fixture.adapter()
        try adapter.change("draft")
        fixture.host.state.revision += 1
        guard case .unexecuted = await attachment.commit() else {
            XCTFail("Stale revision was accepted")
            return
        }
        XCTAssertEqual(fixture.host.state.value, "")
        XCTAssertEqual(adapter.retirements.count, 0)
        attachment.disconnect()
        await fixture.close()
    }
    func testSemanticNoopRetiresKnownLiveWorkWithoutInferringAcceptance() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, adapter) = try await fixture.adapter()
        try adapter.change("")
        let result = await attachment.commit()
        XCTAssertEqual(result, .noChange)
        XCTAssertEqual(fixture.host.state.revision, 0)
        XCTAssertEqual(adapter.retirements.count, 1)
        attachment.disconnect()
        await fixture.close()
    }
}

extension HistoryNativeCoordinatorTests {
    func testQueuedFollowersCannotAutomaticallyRetryRejectedNativePrerequisite() async throws {
        let admitted = XCTestExpectation(description: "Second dependent queued behind the native prerequisite")
        let fixture = try await NativeFieldTestFixture.open(capture: { value in
            if value == "second dependent" { admitted.fulfill() }
            return value
        })
        let (attachment, adapter) = try await fixture.adapter()
        defer { attachment.disconnect() }
        try adapter.change("rejected prerequisite")
        fixture.host.rejectNext = true
        let paused = fixture.host.pauseDelivery()
        let first = ObservedHistoryTask("First dependent completed after rejection") {
            await fixture.commands.submit("first dependent")
        }
        defer { fixture.host.resume(); first.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else { return }
        let second = ObservedHistoryTask("Second dependent completed after rejection") {
            await fixture.commands.submit("second dependent")
        }
        defer { second.task.cancel() }
        guard await waitForHistoryTestSignal(admitted) else { return }
        fixture.host.resume()
        let firstResult = await first.result()
        let secondResult = await second.result()
        let rejected = HistorySubmissionResult.unexecuted(HistoryFailure(
            .prerequisiteRejected, stage: .admission, disposition: .usable))
        XCTAssertEqual(firstResult, rejected)
        XCTAssertEqual(secondResult, rejected)
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        XCTAssertEqual(fixture.host.state.revision, 0)
        XCTAssertEqual(fixture.host.state.value, "")
        await fixture.close()
    }
    func testDeferredNativeBoundaryReturnsFalseUntilCompositionActuallyEnds() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, adapter) = try await fixture.adapter()
        try adapter.change("composing", composing: true)
        XCTAssertFalse(fixture.session.nativeCoordinator.requestSettlement(attachment: attachment.id))
        XCTAssertEqual(fixture.host.state.revision, 0)
        try adapter.change("finished", composing: false)
        await fixture.session.waitForNativeOperations()
        XCTAssertEqual(fixture.host.state.revision, 1)
        XCTAssertEqual(fixture.host.state.value, "finished")
        attachment.disconnect()
        await fixture.close()
    }
    func testSettlementRecapturesMarkedRangeWhenNativeNotificationPrecedesCompositionUpdate() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let (attachment, adapter) = try await fixture.adapter()
        try adapter.change("initial text")
        // Native AppKit can publish its text change before updating the marked range.
        adapter.value = "marked text"
        adapter.composing = true
        XCTAssertFalse(fixture.session.nativeCoordinator.requestSettlement(attachment: attachment.id))
        XCTAssertEqual(fixture.host.state.revision, 0)
        XCTAssertTrue(adapter.composing)
        adapter.composing = false
        fixture.session.nativeCoordinator.compositionChanged(attachment: attachment.id)
        await fixture.session.waitForNativeOperations()
        XCTAssertEqual(fixture.host.state.value, "marked text")
        XCTAssertEqual(fixture.host.state.revision, 1)
        attachment.disconnect()
        await fixture.close()
    }
}
