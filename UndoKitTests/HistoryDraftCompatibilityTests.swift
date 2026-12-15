// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import XCTest

@testable import UndoKit

#if canImport(AppKit)
import AppKit
#endif

@MainActor final class HistoryDraftCompatibilityTests: XCTestCase {
    #if canImport(AppKit)
    func testFailedBindingPreservesTheOriginalDraftThroughDisconnectAndClose() async throws {
        try await verifyRefusedBinding(mapping: "title.replacement")
        try await verifyRefusedBinding(codec: .json(identifier: "changed"))
        try await verifyRefusedBinding(version: 2)
        let json = HistoryCodec<String>.json()
        let unreadable = HistoryCodec<String>(
            identifier: json.identifier, encode: { try json.encode($0) },
            decode: { _ in throw HistoryFailure(.compatibility, stage: .preparation, disposition: .suspended) })
        try await verifyRefusedBinding(codec: unreadable)
        try await verifyRefusedBinding(mapping: "title.replacement", loseReply: true)
    }

    private func verifyRefusedBinding(
        mapping: String = "title.replace", codec: HistoryCodec<String> = .json(),
        version: Int = 1, loseReply: Bool = false
    ) async throws {
        let first = try await closedDraft(losingReply: loseReply)
        let url = try first.journalURL()
        let bytes = try Data(contentsOf: url)
        let domain = first.root.appendingPathComponent("Domain.json")
        let before = try Data(contentsOf: domain)
        let reopened = try await first.reopen()
        let attachment = try reopened.session.attach(owner: NSObject())
        let field = HistoryField<String>(
            id: "title", mappingID: mapping, codec: codec, version: version, commands: reopened.commands,
            read: { try reopened.host.snapshot }, makeCommands: { _, value in [value] })
        do {
            _ = try await attachment.bindAppKit(editors: [(NativeHistoryAppKitTextView(), field)])
            XCTFail("An incompatible declaration was accepted")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .compatibility)
        }
        attachment.disconnect()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        guard case .unexecuted = await reopened.commands.submit("unrelated") else {
            XCTFail("An incompatible draft allowed editing")
            return
        }
        await reopened.session.close()
        await reopened.session.close()
        XCTAssertEqual(reopened.session.status.phase, .closed)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try Data(contentsOf: domain), before)

        let recovered = try await first.reopen()
        let (compatible, restored) = try await recovered.adapter()
        XCTAssertEqual(restored.value, "preserve me")
        guard case .accepted = await compatible.retryDraft() else {
            XCTFail("Retry failed")
            return
        }
        XCTAssertEqual(first.host.state.revision, 1)
        XCTAssertEqual(first.host.state.receipts.count, 1)
        if loseReply { XCTAssertEqual(try Data(contentsOf: domain), before) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        compatible.disconnect()
        await recovered.close()
    }
    #endif

    func testFailedBindAfterOpeningStillRequiresResolution() async throws {
        let fixture = try await NativeFieldTestFixture.open()
        let url = try fixture.journalURL()
        let bytes = Data("{\"format\":987}".utf8)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        do {
            _ = try await fixture.adapter()
            XCTFail("Binding accepted an unsupported journal")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .compatibility)
        }
        _ = await fixture.session.retryDraft()
        _ = await fixture.session.discardDraft()
        _ = await fixture.session.reconcile()
        XCTAssertTrue(fixture.session.status.isEditingBlocked)
        guard case .unexecuted = await fixture.commands.submit("unrelated") else {
            XCTFail("A failed late binding lost its admission barrier")
            return
        }
        await fixture.session.close()
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(fixture.host.state.receipts.isEmpty)
        await fixture.close()
    }

    private func closedDraft(losingReply: Bool) async throws -> NativeFieldTestFixture {
        let first = try await NativeFieldTestFixture.open()
        let (attachment, adapter) = try await first.adapter()
        try adapter.change("preserve me")
        if losingReply {
            first.host.loseNextReply = true
            if case .unresolved(let failure) = await attachment.commit() {
                XCTAssertEqual(failure.disposition, .suspended)
            } else {
                XCTFail("Expected a lost reply")
            }
        }
        await first.session.close()
        attachment.disconnect()
        return first
    }

    func testRecoveryCannotAdmitEditsPastAnUnsupportedOrMisnamedJournal() async throws {
        let first = try await closedDraft(losingReply: false)
        let journal = try first.journalURL()
        let valid = try Data(contentsOf: journal)
        var entry = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        entry["format"] = 987
        try JSONSerialization.data(withJSONObject: entry).write(to: journal)
        let misnamed = journal.deletingLastPathComponent().appendingPathComponent("unexpected.json")
        try await verifyBlockedRecovery(first, at: journal)
        try FileManager.default.moveItem(at: journal, to: misnamed)
        try valid.write(to: misnamed)
        try await verifyBlockedRecovery(first, at: misnamed)
        try FileManager.default.moveItem(at: misnamed, to: journal)
        let recovered = try await first.reopen()
        let (bound, restored) = try await recovered.adapter()
        XCTAssertEqual(restored.value, "preserve me")
        let decision = await bound.discardDraft()
        XCTAssertEqual(decision, .noChange)
        guard case .accepted = await recovered.commands.submit("now allowed") else {
            XCTFail("Resolved draft still blocked editing")
            return
        }
        XCTAssertEqual(first.host.state.receipts.count, 1)
        bound.disconnect()
        await recovered.close()
    }

    private func verifyBlockedRecovery(_ first: NativeFieldTestFixture, at url: URL) async throws {
        enum Recovery: CaseIterable { case retry, discard, reconcile }
        let domain = first.root.appendingPathComponent("Domain.json")
        let originalHost = try Data(contentsOf: domain)
        let refusedBytes = try Data(contentsOf: url)
        for action in Recovery.allCases {
            let reopened = try await first.reopen()
            let session = reopened.session
            XCTAssertEqual(session.status.issue?.cause, .compatibility)
            switch action {
            case .retry: _ = await session.retryDraft()
            case .discard: _ = await session.discardDraft()
            case .reconcile: _ = await session.reconcile()
            }
            XCTAssertTrue(session.status.isEditingBlocked)
            if case .unexecuted(let failure) = await reopened.commands.submit("unrelated") {
                XCTAssertEqual(failure.cause, .compatibility)
            } else {
                XCTFail("Editing escaped the opening failure after \(action)")
            }
            XCTAssertEqual(first.host.state.revision, 0)
            XCTAssertTrue(first.host.state.receipts.isEmpty)
            await session.close()
            XCTAssertEqual(try Data(contentsOf: domain), originalHost)
            XCTAssertEqual(try Data(contentsOf: url), refusedBytes)
        }
    }

    func testLostReplyDoesNotAuthorizeDifferentIntentWithTheSameCommandID() async throws {
        let first = try await closedDraft(losingReply: true)
        let journal = try first.journalURL()
        let original = try Data(contentsOf: journal)
        let domain = first.root.appendingPathComponent("Domain.json")
        let accepted = try Data(contentsOf: domain)
        let conflict = Data("different intent".utf8)
        try first.replacePreparedFingerprint(with: conflict)
        let reopened = try await first.reopen()
        let (bound, _) = try await reopened.adapter()
        guard case .unexecuted = await bound.discardDraft(),
            case .unexecuted(let failure) = await bound.retryDraft()
        else {
            XCTFail("A receipt for different intent authorized a draft decision")
            return
        }
        XCTAssertEqual(failure.cause, .identityConflict)
        XCTAssertTrue(reopened.session.status.requiresDraftDecision)
        guard case .unexecuted = await reopened.commands.submit("unrelated") else {
            XCTFail("A conflicting draft allowed editing")
            return
        }
        bound.disconnect()
        await reopened.session.close()
        let retained = try JSONDecoder().decode(DraftJournalTestEvidence.self, from: Data(contentsOf: journal))
        XCTAssertEqual(retained.prepared?.fingerprint, conflict)
        XCTAssertEqual(try Data(contentsOf: domain), accepted)

        try original.write(to: journal)
        let recovered = try await first.reopen()
        let (restored, _) = try await recovered.adapter()
        guard case .accepted(let receipt) = await restored.retryDraft() else {
            XCTFail("Restoring the original intent did not recover the accepted command")
            return
        }
        let prepared = try JSONDecoder().decode(DraftJournalTestEvidence.self, from: original).prepared
        XCTAssertEqual(receipt.token.command, prepared?.id)
        XCTAssertEqual(first.host.state.receipts.count, 1)
        XCTAssertEqual(first.host.state.revision, 1)
        XCTAssertEqual(try Data(contentsOf: domain), accepted)
        restored.disconnect()
        await recovered.close()
    }

    func testPendingHostOutcomeCanReconcileWhileJournalStillBlocksEditing() async throws {
        let first = try await closedDraft(losingReply: true)
        let journal = try first.journalURL()
        let misnamed = journal.deletingLastPathComponent().appendingPathComponent("unexpected.json")
        try FileManager.default.moveItem(at: journal, to: misnamed)
        let bytes = try Data(contentsOf: misnamed)
        first.host.deferOutcomeLookup = true
        let reopened = try await first.reopen()
        XCTAssertEqual(reopened.session.status.issue?.cause, .compatibility)
        first.host.deferOutcomeLookup = false
        guard case .accepted? = await reopened.session.reconcile() else {
            XCTFail("Recovery must still resolve a pending host outcome")
            return
        }
        guard case .unexecuted = await reopened.commands.submit("unrelated") else {
            XCTFail("Resolving the receipt must not resolve journal compatibility")
            return
        }
        XCTAssertEqual(first.host.state.receipts.count, 1)
        XCTAssertEqual(first.host.state.revision, 1)
        await reopened.session.close()
        XCTAssertEqual(try Data(contentsOf: misnamed), bytes)
        await first.close()
    }
}

extension HistoryDraftCompatibilityTests {
    func testMixedDirectoryGrantsNoFieldBindingOrCleanupBeforeCompatibleReopen() async throws {
        let first = try await closedDraft(losingReply: false)
        let journal = try first.journalURL()
        let valid = try Data(contentsOf: journal)
        let invalid = journal.deletingLastPathComponent().appendingPathComponent("unexpected.json")
        try valid.write(to: invalid)

        let refused = try await first.reopen()
        XCTAssertEqual(refused.session.status.issue?.cause, .compatibility)
        XCTAssertEqual(refused.session.status.issue?.stage, .admission)
        XCTAssertFalse(refused.session.status.requiresDraftDecision)
        do {
            _ = try await refused.adapter()
            XCTFail("A valid entry granted binding authority despite the invalid directory")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .compatibility)
        }
        await refused.session.close()
        XCTAssertEqual(try Data(contentsOf: journal), valid)
        XCTAssertEqual(try Data(contentsOf: invalid), valid)
        XCTAssertTrue(first.host.state.receipts.isEmpty)

        try FileManager.default.removeItem(at: invalid)
        let recovered = try await first.reopen()
        let (attachment, restored) = try await recovered.adapter()
        XCTAssertEqual(restored.value, "preserve me")
        let decision = await attachment.discardDraft()
        XCTAssertEqual(decision, .noChange)
        attachment.disconnect()
        await recovered.close()
    }

    func testOpeningReportsCapacityAndUnreadableJournalStages() async throws {
        let limits = HistoryLimits(maxPayloadBytes: 1_024)
        let first = try await NativeFieldTestFixture.open(limits: limits)
        let journal = try first.journalURL()
        await first.session.close()
        try FileManager.default.createDirectory(
            at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data(repeating: 0, count: 4_097)
        try bytes.write(to: journal)
        let oversized = try await NativeFieldTestFixture.open(
            host: first.host, mode: .existing, sessions: first.sessions, limits: limits)
        XCTAssertEqual(oversized.session.status.issue?.cause, .capacity)
        XCTAssertEqual(oversized.session.status.issue?.stage, .admission)
        await oversized.session.close()
        XCTAssertEqual(try Data(contentsOf: journal), bytes)

        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
        let unreadable = try await NativeFieldTestFixture.open(
            host: first.host, mode: .existing, sessions: first.sessions, limits: limits)
        XCTAssertEqual(unreadable.session.status.issue?.cause, .storage)
        XCTAssertEqual(unreadable.session.status.issue?.stage, .preparation)
        guard case .unexecuted(let failure) = await unreadable.commands.submit("unrelated") else {
            XCTFail("An unreadable entry allowed editing")
            return
        }
        XCTAssertEqual(failure.cause, .storage)
        await unreadable.session.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertTrue(first.host.state.receipts.isEmpty)
        await first.close()
    }
}
