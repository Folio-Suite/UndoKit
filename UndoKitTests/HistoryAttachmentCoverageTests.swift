// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryAttachmentCoverageTests: XCTestCase {
    private final class PresentationOwner {
        var statuses: [HistorySessionStatus] = []
    }

    func testAttachmentReportsStatusAndDisconnectRetiresPresentationOnly() async throws {
        let directory = try sessionTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let operation = try sessionTestOperation(SessionTestHost())
        let session = await owners.open(
            configuration: applicationConfig(directory), lease: SessionTestLease(), operations: [operation.erased])
        let presentation = PresentationOwner()
        let attachment = try session.attach(owner: presentation) { owner, status in
            owner.statuses.append(status)
        }

        XCTAssertEqual(session.attachmentCount, 1)
        XCTAssertEqual(attachment.status.phase, .ready)
        XCTAssertFalse(attachment.status.isEditingBlocked)
        XCTAssertEqual(presentation.statuses.last, session.status)

        attachment.isAvailable = false
        XCTAssertFalse(attachment.isAvailable)
        attachment.isAvailable = true
        XCTAssertTrue(attachment.isAvailable)

        let commands = try session.commands(for: operation)
        assertAccepted(await commands.submit(4))
        XCTAssertTrue(attachment.undoManager.canUndo)
        attachment.undoManager.registerUndo(withTarget: NSObject()) { _ in }
        XCTAssertTrue(attachment.status.isEditingBlocked)
        XCTAssertEqual(presentation.statuses.last, attachment.status)
        try await attachment.reconcileNativeRegistrations()
        XCTAssertFalse(attachment.status.isEditingBlocked)
        XCTAssertTrue(attachment.undoManager.canUndo)

        attachment.disconnect()
        let notifications = presentation.statuses.count
        XCTAssertEqual(session.attachmentCount, 0)
        XCTAssertEqual(session.status.phase, .ready)
        guard case .unexecuted(let failure) = await attachment.undo() else {
            XCTFail("Disconnected presentation remained able to request Undo")
            return
        }
        XCTAssertEqual(failure.cause, .identityConflict)
        XCTAssertEqual(session.status.phase, .ready)
        do {
            try await attachment.reconcileNativeRegistrations()
            XCTFail("Disconnected presentation certified native registrations")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .identityConflict)
        }
        assertAccepted(await session.undo())
        XCTAssertEqual(presentation.statuses.count, notifications)
        await session.close()
    }
}
