// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import DurableNotesCore
import Foundation
@testable import UndoKit
import XCTest

@MainActor final class NotesSharedTipTests: XCTestCase {
    // Fork the document, converge on identical values, then submit the same encoded command to both copies.
    func testMatchingFinalReceiptDoesNotHideEarlierForkedReceipts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("Local")
        let remote = root.appendingPathComponent("Remote")
        let owners = HistorySessions()
        let lease = NotesDocumentLease(directory: local)
        let base = await lease.openSession(in: owners, mode: .create)
        let generation = try XCTUnwrap(base.snapshot.generation)
        let commands = try lease.commands(in: base)
        let commonCommand = try await commands.encode([
            NoteChange(field: .body, expected: "", replacement: "Shared body")
        ], generation: generation)
        await base.close()
        try FileManager.default.copyItem(at: local, to: remote)

        var receipts: [HistoryReceipt] = []
        for (url, predecessor) in [(local, "Local predecessor"), (remote, "Remote predecessor")] {
            let session = try await NotesSession.openExisting(at: url)
            guard case .accepted = await session.edit(title: predecessor, body: ""),
                  case .accepted = await session.edit(title: "Shared title", body: ""),
                  case .accepted(let receipt) = await session.history.advanced.submit(commonCommand) else {
                return XCTFail("Could not establish the shared final command on each fork")
            }
            receipts.append(receipt)
            let readout = try await session.read()
            XCTAssertEqual(readout.note, Note(title: "Shared title", body: "Shared body"))
            try await session.close()
        }
        XCTAssertEqual(receipts[0], receipts[1])

        let localNote = local.appendingPathComponent("Note.json")
        let remoteBytes = try Data(contentsOf: remote.appendingPathComponent("Note.json"))
        try remoteBytes.write(to: localNote, options: .atomic)
        do {
            let mixed = try await NotesSession.openExisting(at: local)
            XCTFail("Reopened divergent history on the strength of one shared final receipt")
            try? await mixed.close()
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        XCTAssertEqual(try Data(contentsOf: localNote), remoteBytes)
    }
}
