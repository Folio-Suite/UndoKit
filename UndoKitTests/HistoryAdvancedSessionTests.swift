// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

private extension SessionTestHost {
    func acceptedValuesByMember() -> [UUID: Int] {
        var values: [UUID: Int] = [:]
        for case .accepted(let effects) in receipts.values {
            for effect in effects { values[effect.memberID] = effect.redo }
        }
        return values
    }
}

@MainActor final class HistoryAdvancedSessionTests: XCTestCase {
    private struct Fixture {
        let directory: URL
        let configuration: HistorySessionConfiguration
        let host: SessionTestHost
        let session: HistorySession
        let operation: HistoryOperation<Int>
        let commands: HistoryCommands<Int>
    }

    private func openSession(limits: HistoryLimits = HistoryLimits()) async throws -> Fixture {
        let directory = try sessionTestDirectory()
        let owners = HistorySessions()
        addTeardownBlock {
            await owners.closeAll()
            try? FileManager.default.removeItem(at: directory)
        }
        let host = SessionTestHost()
        let operation = try HistoryOperation<Int>(
            operation: "test.add", commandCodec: .json(), effectCodec: .json(), handler: host,
            fingerprint: { try JSONEncoder().encode($0) },
            metadata: { values in
                HistoryOperationMetadata(presentation: payload(values.reduce(0, +)))
            })
        let configuration = HistorySessionConfiguration(
            historyURL: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, limits: limits)
        let session = await owners.open(
            configuration: configuration, lease: SessionTestLease(), operations: [operation.erased])
        return try Fixture(directory: directory, configuration: configuration, host: host,
            session: session, operation: operation, commands: session.commands(for: operation))
    }

    // Match the opaque evidence to host receipts without delivering another live edit.
    func testPagedReconstructionAndActionNamesReferToTheSameAcceptedGroups() async throws {
        let fixture = try await openSession()
        let reader: any HistoryReading = fixture.session.advanced
        let retention: any HistoryRetentionManaging = fixture.session.advanced
        let start = try retention.createCheckpoint(id: UUID(), name: "Start", state: payload(0))
        assertAccepted(await fixture.commands.submit(3))
        assertAccepted(await fixture.commands.submitGroup([4, 5]))

        let entries = try reader.historyPage(limit: 2)
        let first = try XCTUnwrap(entries.first)
        let last = try XCTUnwrap(entries.last)
        let identity = try reader.readIdentity()
        XCTAssertEqual(identity.latestGroupID, last.groupID)
        XCTAssertEqual(try reader.presentation(forGroup: first.groupID), payload(3))
        let labels = try reader.nativeActionNames { label in
            String(bytes: label.data, encoding: .utf8).map { "Add " + $0 }
        }
        XCTAssertEqual(labels.names.undo, "Add 9")
        XCTAssertEqual(labels.snapshot, fixture.session.snapshot)

        let plan = try reader.beginRecoveryPlan(
            from: .checkpoint(start.id), to: .group(last.groupID), using: .acceptedEffects)
        XCTAssertEqual(try reader.recoveryCheckpoint(plan)?.state, payload(0))
        let page = try reader.recoveryPage(plan, limit: 1)
        XCTAssertEqual(page.steps.map(\.groupID), [first.groupID])
        let next = try reader.recoveryPage(plan, after: XCTUnwrap(page.nextCursor), limit: 1)
        XCTAssertEqual(next.steps.map(\.groupID), [last.groupID])
        XCTAssertNil(next.nextCursor)
        let receipts = await fixture.host.acceptedValuesByMember()
        var effects: [Int] = []
        for step in page.steps + next.steps {
            for ordinal in 0..<step.memberCount {
                let member = try reader.recoveryMaterial(plan, groupID: step.groupID, ordinal: ordinal)
                XCTAssertEqual(member.ordinal, ordinal)
                XCTAssertFalse(member.payload.data.isEmpty)
                effects.append(try XCTUnwrap(receipts[member.memberID]))
            }
        }
        XCTAssertEqual(effects, [3, 4, 5])
        reader.releaseRecoveryPlan(plan)
        XCTAssertThrowsError(try reader.recoveryPage(plan, limit: 1))

        let reverse = try reader.beginRecoveryPlan(to: .group(first.groupID), using: .acceptedEffects)
        XCTAssertEqual(reverse.direction, .reverse)
        reader.cancelRecoveryPlan(reverse)
        XCTAssertThrowsError(try reader.recoveryPage(reverse, limit: 1))
        XCTAssertEqual(try reader.readIdentity(), identity)
        let delivered = await fixture.host.delivered()
        XCTAssertEqual(delivered, [3, 4, 5])
    }

    // Detail can be pruned independently of a checkpoint that still has a state hold.
    func testReleasingEachHoldRetiresOnlyItsProtectedMaterial() async throws {
        let fixture = try await openSession(limits: HistoryLimits(maxUndoGroups: 1))
        let reader: any HistoryReading = fixture.session.advanced
        let retention: any HistoryRetentionManaging = fixture.session.advanced
        assertAccepted(await fixture.commands.submit(1))
        let first = try XCTUnwrap(reader.readIdentity().latestGroupID)
        let state = try retention.createCheckpoint(name: "One", state: payload(1))
        let held = try retention.holdState(state.id)
        let detail = try retention.holdDetail(from: first, through: first)
        assertAccepted(await fixture.commands.submit(2))
        let last = try XCTUnwrap(reader.readIdentity().latestGroupID)
        let boundary = try retention.createCheckpoint(name: "Three", state: payload(3))
        let policy = HistoryRetentionPolicy(targetDetailedGroups: 0)
        XCTAssertEqual(Set(try retention.retentionHolds().map(\.id)), [held.id, detail.id])
        XCTAssertEqual(try retention.consolidateHistory(through: boundary.id, policy: policy).removedGroups, 0)

        try retention.releaseHold(detail.id)
        XCTAssertEqual(try retention.consolidateHistory(through: boundary.id, policy: policy).removedGroups, 1)
        XCTAssertEqual(try reader.checkpoint(id: state.id)?.state, payload(1))
        XCTAssertEqual(try reader.historyPage(limit: 2).map(\.groupID), [last])
        try retention.releaseHold(held.id)
        _ = try retention.consolidateHistory(through: boundary.id, policy: policy)
        XCTAssertNil(try reader.checkpoint(id: state.id))
        XCTAssertEqual(try reader.checkpoints(limit: 2).map(\.id), [boundary.id])
    }

    func testRecordingBaselineAndResourceReferencesTravelWithCoordinatedCopy() async throws {
        let fixture = try await openSession()
        let advanced = fixture.session.advanced
        let reference = HistoryObjectReference(storeID: UUID(), objectKey: "photo", versionKey: "one")
        let destination = fixture.directory.appendingPathComponent("Copy.sqlite")
        XCTAssertNil(try advanced.setRecording(.off))
        assertAccepted(await fixture.commands.submit(2))
        XCTAssertThrowsError(try advanced.setRecording(.on)) { error in
            XCTAssertEqual((error as? HistoryFailure)?.cause, .invalidInput)
        }
        XCTAssertEqual(try advanced.recordingMode(), .off)
        let id = try XCTUnwrap(advanced.setRecording(.on, baseline: payload(2), resources: [reference]))
        XCTAssertEqual(try advanced.recordingMode(), .on)
        XCTAssertEqual(try advanced.checkpoint(id: id)?.state, payload(2))
        assertAccepted(await fixture.commands.submit(3))

        var requirements: [HistoryRequiredObject] = []
        try await advanced.withRequiredObjects(in: reference.storeID) { fenced in
            requirements = try fenced.requiredObjects(in: reference.storeID, limit: 1).objects
            XCTAssertThrowsError(try fenced.setRecording(.off)) { error in
                XCTAssertEqual((error as? HistoryFailure)?.cause, .busy)
            }
        }
        XCTAssertEqual(requirements.map(\.reference), [reference])
        XCTAssertEqual(requirements.map(\.referenceCount), [1])

        // The copy and host snapshot must stop at the same edit even as the original advances.
        let original = try advanced.historyPage(limit: 10)
        var captured: [Int] = []
        try await advanced.withCoordinatedCopy(to: destination) { url in
            XCTAssertEqual(url.standardizedFileURL, destination.standardizedFileURL.resolvingSymlinksInPath())
            captured = await fixture.host.delivered()
        }
        XCTAssertEqual(captured, [2, 3])
        assertAccepted(await fixture.commands.submit(4))
        let copy = try await HistoryStore.open(at: destination, workingIdentity: fixture.configuration.workingIdentity,
            mode: .existing, access: .readOnly)
        XCTAssertEqual(try copy.historyPage(scope: fixture.configuration.scope, limit: 10), original)
        XCTAssertEqual(try copy.requiredObjects(in: reference.storeID, limit: 1).objects, requirements)
        XCTAssertEqual(try advanced.historyPage(limit: 10).count, original.count + 1)
        try await copy.close()
    }
}

// MARK: - Session lifetime and recovery

extension HistoryAdvancedSessionTests {
    // The quarantined copy must still explain the pending transaction after the live scope moves on.
    func testUnresolvedResetPreservesEvidenceAndRetiresCommandHandles() async throws {
        let fixture = try await openSession()
        let advanced = fixture.session.advanced
        let before = try advanced.readIdentity()
        let paused = XCTestExpectation(description: "Host applied the edit before losing its reply")
        await fixture.host.pauseNextAndLoseReply(signaling: paused)
        let edit = ObservedHistoryTask("Unresolved edit") { await fixture.commands.submit(5) }
        defer { edit.task.cancel() }
        guard await waitForHistoryTestSignal(paused) else {
            await fixture.host.resume()
            return
        }
        XCTAssertThrowsError(try advanced.setRecording(.off)) { error in
            XCTAssertEqual((error as? HistoryFailure)?.cause, .busy)
        }
        await fixture.host.resume()
        guard case .unresolved = await edit.result() else {
            XCTFail("Missing unresolved outcome")
            return
        }
        XCTAssertEqual(try advanced.readIdentity().generation, before.generation)
        let quarantine = fixture.directory.appendingPathComponent("Quarantine.sqlite")
        let generation = try advanced.resetUnresolvedHistory(adopting: payload(5), quarantineAt: quarantine)
        XCTAssertNotEqual(generation, before.generation)
        XCTAssertEqual(try advanced.readIdentity().generation, generation)
        XCTAssertEqual(fixture.session.status.phase, .ready)
        guard case .unexecuted(let refusal) = await fixture.commands.submit(6) else {
            XCTFail("Retired command handle was reused")
            return
        }
        XCTAssertEqual(refusal.cause, .identityConflict)
        let delivered = await fixture.host.delivered()
        XCTAssertEqual(delivered, [5])
        let copy = try await HistoryStore.open(at: quarantine, workingIdentity: fixture.configuration.workingIdentity,
            mode: .existing, access: .readOnly)
        let preserved = try copy.inspectScope(before.scope)
        XCTAssertEqual(preserved.generation, before.generation)
        XCTAssertTrue(preserved.isSuspended)
        XCTAssertEqual(preserved.pendingRecoveryCount, 1)
        try await copy.close()
    }

    func testClosedSessionRefusesEncodedSubmissionsAndMaintenance() async throws {
        let fixture = try await openSession()
        let advanced = fixture.session.advanced
        await fixture.session.close()
        XCTAssertThrowsError(try advanced.readIdentity()) { error in
            XCTAssertEqual((error as? HistoryFailure)?.cause, .busy)
        }
        let result = await advanced.submit(HistoryCommand(fingerprint: Data([1]), payload: payload(1)))
        XCTAssertEqual(result, .unexecuted(HistoryFailure(.busy, stage: .admission, disposition: .usable)))
        let delivered = await fixture.host.delivered()
        XCTAssertTrue(delivered.isEmpty)
    }

    #if DEBUG
    // The host already accepted the command. Reopen must consume its receipt without applying it again.
    func testSingleCommandFinalizationFailureReopensWithoutRedelivery() async throws {
        let fixture = try await openSession()
        let result = await fixture.commands.submitWithInjectedFinalizationFailure(7)
        guard case .unresolved(let failure) = result else {
            XCTFail("Expected lost finalization")
            return
        }
        XCTAssertEqual(failure.cause, .storage)
        XCTAssertEqual(failure.stage, .finalization)
        XCTAssertTrue(fixture.session.snapshot.isSuspended)
        await fixture.session.close()
        let owners = HistorySessions()
        let configuration = applicationConfig(fixture.directory, scope: fixture.configuration.scope,
            working: fixture.configuration.workingIdentity, mode: .existing)
        let session = await owners.open(configuration: configuration, lease: SessionTestLease(),
            operations: [fixture.operation.erased])
        XCTAssertEqual(session.status.phase, .ready)
        XCTAssertEqual(try session.advanced.historyPage(limit: 2).map(\.memberCount), [1])
        let delivered = await fixture.host.delivered()
        XCTAssertEqual(delivered, [7])
        await owners.closeAll()
    }
    #endif

    // Invalid requests must neither consume the only plan slot nor retire an existing plan.
    func testInvalidRecoveryBoundsAndCancelledAdmissionPreservePlanCapacity() async throws {
        let fixture = try await openSession(limits: HistoryLimits(maxRecoveryPlans: 1))
        let reader: any HistoryReading = fixture.session.advanced
        let retention: any HistoryRetentionManaging = fixture.session.advanced
        assertAccepted(await fixture.commands.submit(1))
        let first = try XCTUnwrap(reader.readIdentity().latestGroupID)
        let checkpoint = try retention.createCheckpoint(name: "One", state: payload(1))
        assertAccepted(await fixture.commands.submit(2))
        let last = try XCTUnwrap(reader.readIdentity().latestGroupID)
        XCTAssertThrowsError(try reader.beginRecoveryPlan(
            from: .checkpoint(UUID()), to: .group(last), using: .acceptedEffects)
        ) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .compatibility) }
        XCTAssertThrowsError(try reader.beginRecoveryPlan(
            from: .checkpoint(checkpoint.id), to: .group(first), using: .acceptedEffects)
        ) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput) }

        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try reader.beginRecoveryPlan(to: .group(first), using: .acceptedEffects)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled plan claimed capacity")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .cancelled)
        }

        let plan = try reader.beginRecoveryPlan(
            from: .checkpoint(checkpoint.id), to: .group(last), using: .acceptedEffects)
        defer { reader.releaseRecoveryPlan(plan) }
        XCTAssertThrowsError(try reader.recoveryPage(plan, limit: 0)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .capacity)
        }
        XCTAssertThrowsError(try reader.recoveryPage(plan, after: plan.targetSequence + 1, limit: 1)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
        }
        XCTAssertThrowsError(try reader.recoveryMaterial(plan, groupID: first, ordinal: 0)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
        }
        XCTAssertEqual(try reader.recoveryPage(plan, limit: 1).steps.map(\.groupID), [last])
    }

    func testRefusedGenerationChangesKeepUndoAndCommandHandlesLive() async throws {
        let fixture = try await openSession()
        let advanced = fixture.session.advanced
        assertAccepted(await fixture.commands.submit(1))
        let before = try advanced.readIdentity()
        let quarantine = fixture.directory.appendingPathComponent("Unused.sqlite")
        XCTAssertThrowsError(try advanced.resetUnresolvedHistory(adopting: payload(1), quarantineAt: quarantine)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path))
        let invalid = HistoryPayload(family: "", data: Data([1]))
        XCTAssertThrowsError(try advanced.clearHistory(adopting: invalid)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .capacity)
        }
        XCTAssertEqual(try advanced.readIdentity(), before)
        assertAccepted(await fixture.session.undo())
        assertAccepted(await fixture.commands.submit(2))
        let delivered = await fixture.host.delivered()
        XCTAssertEqual(delivered, [1, -1, 2])
    }

    // Keep both endpoints while pruning the middle. A new range cannot span the missing group.
    func testInvalidHoldsAndPruningRequestsPreserveProtectionAcrossAGap() async throws {
        let fixture = try await openSession(limits: HistoryLimits(maxUndoGroups: 1))
        let advanced = fixture.session.advanced
        let retention: any HistoryRetentionManaging = advanced
        assertAccepted(await fixture.commands.submit(1))
        let first = try XCTUnwrap(advanced.readIdentity().latestGroupID)
        let protected = try retention.holdDetail(from: first, through: first)
        assertAccepted(await fixture.commands.submit(2))
        assertAccepted(await fixture.commands.submit(3))
        let last = try XCTUnwrap(advanced.readIdentity().latestGroupID)
        let boundary = try retention.createCheckpoint(name: "Six", state: payload(6))
        let missing = UUID()
        XCTAssertThrowsError(try retention.holdState(boundary.id, id: protected.id)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict)
        }
        XCTAssertThrowsError(try retention.holdState(missing)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
        }
        XCTAssertThrowsError(try retention.holdDetail(from: last, through: first)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
        }
        XCTAssertThrowsError(try retention.releaseHold(missing)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
        }
        for policy in [
            HistoryRetentionPolicy(targetDetailedGroups: -1),
            HistoryRetentionPolicy(targetDetailedGroups: 0, keptCheckpointIDs: [missing]),
        ] {
            XCTAssertThrowsError(try retention.consolidateHistory(through: boundary.id, policy: policy)) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .invalidInput)
            }
        }
        XCTAssertEqual(try advanced.historyPage(limit: 3).count, 3)
        let result = try retention.consolidateHistory(through: boundary.id, policy: .init(targetDetailedGroups: 0))
        XCTAssertEqual(result.removedGroups, 1)
        XCTAssertEqual(try advanced.historyPage(limit: 3).map(\.groupID), [first, last])
        XCTAssertThrowsError(try retention.holdDetail(from: first, through: last)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .compatibility)
        }
        XCTAssertEqual(try retention.retentionHolds(), [protected])
    }
}
