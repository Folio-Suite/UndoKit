// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import DurableNotesCore
import Foundation
import UndoKit
import XCTest

@MainActor final class NotesSyncTests: XCTestCase {
    func testMixedDocumentAndHistoryRefuseUndoEvenWhenValuesMatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (local, remote, _) = try await forkDocument(in: root)
        for (url, predecessor) in [(local, "Local predecessor"), (remote, "Remote predecessor")] {
            let session = try await NotesSession.openExisting(at: url)
            guard case .accepted = await session.edit(title: predecessor, body: "Body"),
                  case .accepted = await session.edit(title: "Same final title", body: "Body") else {
                return XCTFail("Expected both fork edits to succeed")
            }
            try await session.close()
        }
        let localNote = local.appendingPathComponent("Note.json")
        let remoteBytes = try Data(contentsOf: remote.appendingPathComponent("Note.json"))
        try replace(localNote, with: remoteBytes)
        do {
            let mismatched = try await NotesSession.openExisting(at: local)
            _ = await mismatched.undo()
            XCTFail("Opened a remote document with the local fork's history")
            try? await mismatched.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        XCTAssertEqual(try Data(contentsOf: localNote), remoteBytes)

        let intact = try await NotesSession.openExisting(at: remote)
        guard case .accepted = await intact.undo() else { return XCTFail("Paired Undo failed") }
        let restored = try await intact.read()
        XCTAssertEqual(restored.note.title, "Remote predecessor")
        try await intact.close()
    }

    func testRemoteReplacementDuringDeliveryPreservesRemoteDocumentAndReceipts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (local, remote, _) = try await forkDocument(in: root)
        let session = try await NotesSession.openExisting(at: local)
        let other = try await NotesSession.openExisting(at: remote)
        guard case .accepted = await other.edit(title: "Base", body: "Remote body") else {
            return XCTFail("Remote edit failed")
        }
        try await other.close()
        let localNote = local.appendingPathComponent("Note.json")
        let original = try Data(contentsOf: localNote)
        let remoteBytes = try Data(contentsOf: remote.appendingPathComponent("Note.json"))

        await session.delayNextDelivery()
        let delivery = Task { await session.edit(title: "Local title", body: "Body") }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await session.isDeliveryDelayed()), ContinuousClock.now < deadline { await Task.yield() }
        let delayed = await session.isDeliveryDelayed()
        XCTAssertTrue(delayed)
        try replace(localNote, with: remoteBytes)
        await session.resumeDelivery()
        let result = await delivery.value
        guard case .unresolved = result else { return XCTFail("Stale delivery completed: \(result)") }
        XCTAssertEqual(try Data(contentsOf: localNote), remoteBytes)
        guard case .unresolved? = await session.history.reconcile() else {
            return XCTFail("A foreign file is not evidence of local rejection")
        }
        // The live writer knows its file comparison failed before any write began.
        try replace(localNote, with: original)
        guard case .rejected? = await session.history.reconcile() else {
            return XCTFail("Restoring the live preimage should prove that this writer did nothing")
        }
        guard case .accepted = await session.edit(title: "Fresh", body: "Body") else {
            return XCTFail("Could not resume after restoring the matching document")
        }
        try await session.close()
    }

    // An absent receipt after a sync cannot by itself establish whether the other writer applied the edit.
    func testColdReopenRequiresPositiveOutcomeEvidenceForDeliveredToken() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (local, remote, _) = try await forkDocument(in: root)
        let localNote = local.appendingPathComponent("Note.json")
        let original = try Data(contentsOf: localNote)
        let localSession = try await NotesSession.openExisting(at: local)
        let remoteSession = try await NotesSession.openExisting(at: remote)
        guard case .accepted = await remoteSession.edit(title: "Remote", body: "Body") else {
            return XCTFail("Remote edit failed")
        }
        try await remoteSession.close()
        let foreign = try Data(contentsOf: remote.appendingPathComponent("Note.json"))
        try replace(localNote, with: foreign)
        guard case .unresolved = await localSession.edit(title: "Local", body: "Body") else {
            return XCTFail("Stale delivery was accepted")
        }
        try await localSession.close()
        try await assertIdentityConflict(at: local)
        try replace(localNote, with: original)

        do {
            let unexpected = try await NotesSession.openExisting(at: local)
            XCTFail("Opened without a receipt for the unresolved token")
            try? await unexpected.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .unresolved)
        }
        let lease = NotesDocumentLease(directory: local)
        let restored = await lease.openSession(in: HistorySessions(), mode: .existing)
        XCTAssertEqual(restored.status.phase, .suspended)
        guard case .unresolved? = await restored.reconcile() else {
            return XCTFail("A cold reader inferred rejection from a missing receipt")
        }
        XCTAssertEqual(try Data(contentsOf: localNote), original)
        let readout = try await lease.read()
        XCTAssertEqual(readout.deliveryCount, 0)
        await restored.close()
    }

    func testGenerationAdoptionReopensAndRefusesThePreviousHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (local, old, pristine) = try await forkDocument(in: root)
        let localNote = local.appendingPathComponent("Note.json")
        let legacy = try withoutGeneration(Data(contentsOf: localNote))
        try replace(localNote, with: legacy)
        let session = try await NotesSession.openExisting(at: local)
        let previous = session.history.snapshot.generation
        try replace(localNote, with: legacy + Data([0x20]))
        do {
            try await session.clearHistory()
            XCTFail("Cleared the history of a changed file")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        XCTAssertEqual(session.history.snapshot.generation, previous)
        try replace(localNote, with: legacy)
        try await session.clearHistory()
        let generation = try XCTUnwrap(session.history.snapshot.generation)
        XCTAssertNotEqual(previous, generation)
        try await session.close()
        let adoptedBytes = try Data(contentsOf: localNote)
        try replace(localNote, with: pristine)
        try await assertIdentityConflict(at: local)
        try replace(localNote, with: adoptedBytes)
        let adopted = try await NotesSession.openExisting(at: local)
        XCTAssertEqual(adopted.history.snapshot.generation, generation)
        XCTAssertFalse(adopted.history.status.canUndo)
        guard case .accepted = await adopted.edit(title: "New generation", body: "Body") else {
            return XCTFail("Adopted generation could not edit")
        }
        try await adopted.close()

        let current = try Data(contentsOf: local.appendingPathComponent("Note.json"))
        try replace(old.appendingPathComponent("Note.json"), with: current)
        try await assertIdentityConflict(at: old)
        try replace(localNote, with: withoutGeneration(current))
        try await assertIdentityConflict(at: local)
    }

    private func withoutGeneration(_ bytes: Data) throws -> Data {
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        fields.removeValue(forKey: "generation")
        return try JSONSerialization.data(withJSONObject: fields)
    }

    private func assertIdentityConflict(at url: URL) async throws {
        do {
            let unexpected = try await NotesSession.openExisting(at: url)
            XCTFail("Opened a mismatched document and history")
            try? await unexpected.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
    }

    private func replace(_ url: URL, with bytes: Data) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do { try bytes.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    private func forkDocument(in root: URL) async throws -> (URL, URL, Data) {
        let local = root.appendingPathComponent("Local")
        let remote = root.appendingPathComponent("Remote")
        let session = try await NotesSession.open(at: local)
        let pristine = try Data(contentsOf: local.appendingPathComponent("Note.json"))
        guard case .accepted = await session.edit(title: "Base", body: "Body") else {
            XCTFail("Could not establish the shared baseline")
            throw CocoaError(.fileWriteUnknown)
        }
        try await session.close()
        try FileManager.default.copyItem(at: local, to: remote)
        return (local, remote, pristine)
    }
}
