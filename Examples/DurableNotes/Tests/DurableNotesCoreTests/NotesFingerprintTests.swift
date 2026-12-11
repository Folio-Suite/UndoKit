// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import DurableNotesCore
import XCTest

@MainActor final class NotesFingerprintTests: XCTestCase {
    func testTwoKiBBodyEditsSupportUndoAndRedoAfterReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = String(repeating: "a", count: 2 * 1024)
        let second = String(repeating: "b", count: 2 * 1024)
        let session = try await NotesSession.open(at: root)
        let insert = await session.edit(title: "", body: first)
        let replace = await session.edit(title: "", body: second)
        try await session.close()
        guard case .accepted = insert else { return XCTFail("Inserting the body returned \(insert)") }
        guard case .accepted = replace else { return XCTFail("Replacing the body returned \(replace)") }

        let reopened = try await NotesSession.openExisting(at: root)
        let saved = try await reopened.read()
        XCTAssertEqual(saved.note.body, second)
        guard case .accepted = await reopened.undo() else { return XCTFail("Undo failed") }
        let undone = try await reopened.read()
        XCTAssertEqual(undone.note.body, first)
        guard case .accepted = await reopened.redo() else { return XCTFail("Redo failed") }
        let redone = try await reopened.read()
        XCTAssertEqual(redone.note.body, second)
        XCTAssertEqual(redone.applicationCount, 4)
        XCTAssertEqual(redone.receiptCount, 4)
        try await reopened.close()
    }
}
