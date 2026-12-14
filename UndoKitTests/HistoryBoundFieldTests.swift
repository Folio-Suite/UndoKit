// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit)
import AppKit
import XCTest

@testable import UndoKit

@MainActor final class HistoryBoundFieldTests: XCTestCase {
    func testCompetingDeclarationCannotReplaceTheDraftDuringSuspendedBinding() async throws {
        _ = NSApplication.shared
        let fixture = try await NativeFieldTestFixture.open()
        let gate = NativeFieldReadGate()
        let slow = HistoryField<String>(
            id: "title", mappingID: "other", codec: .json(), commands: fixture.commands,
            read: {
                await gate.pause()
                return try fixture.host.snapshot
            }, makeCommands: { _, value in [value] })
        let presenting = try fixture.session.attach(owner: NSObject())
        let binding = Task { try await presenting.bindAppKit(editors: [(NativeHistoryAppKitTextView(), slow)]) }
        await gate.waitUntilStarted()
        let (winner, adapter) = try await fixture.adapter()
        try adapter.change("preserved", composing: true)
        let url = try fixture.journalURL()
        let original = try Data(contentsOf: url)
        gate.resume()
        do {
            _ = try await binding.value
            XCTFail("A competing mapping replaced the bound field")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        presenting.disconnect()
        XCTAssertEqual(try Data(contentsOf: url), original)
        winner.disconnect()
        await fixture.session.close()
        let reopened = try await fixture.reopen()
        let (fresh, restored) = try await reopened.adapter()
        XCTAssertEqual(restored.value, "preserved")
        XCTAssertTrue(reopened.host.state.receipts.isEmpty)
        fresh.disconnect()
        await reopened.close()
    }

    func testEmptyCodecCannotCreateAPhantomRecoveryObligation() async throws {
        _ = NSApplication.shared
        let fixture = try await NativeFieldTestFixture.open()
        let field = HistoryField<String>(
            id: "title", mappingID: "title.replace", codec: .json(identifier: ""), commands: fixture.commands,
            read: { try fixture.host.snapshot }, makeCommands: { _, value in [value] })
        let attachment = try fixture.session.attach(owner: NSObject())
        do {
            _ = try await attachment.bindAppKit(editors: [(NativeHistoryAppKitTextView(), field)])
            XCTFail("Empty codec identifier accepted")
        } catch let failure as HistoryFailure {
            XCTAssertEqual(failure.cause, .invalidInput)
        }
        attachment.disconnect()
        guard case .accepted = await fixture.commands.submit("independent") else {
            XCTFail("Refusing an invalid declaration blocked an unrelated Command")
            await fixture.close()
            return
        }
        XCTAssertEqual(fixture.host.state.receipts.count, 1)
        await fixture.close()
    }

    func testDisconnectedPresentationCannotPublishTheFirstFieldDuringASecondRead() async throws {
        _ = NSApplication.shared
        let first = try await NativeFieldTestFixture.open()
        let (previous, adapter) = try await first.adapter()
        try adapter.change("must survive", composing: true)
        await first.session.close()
        previous.disconnect()
        let fixture = try await first.reopen()
        let url = try fixture.journalURL()
        let original = try Data(contentsOf: url)
        let gate = NativeFieldReadGate()
        let delayed = HistoryField<String>(
            id: "notes", mappingID: "notes.replace", codec: .json(), commands: fixture.commands,
            read: {
                await gate.pause()
                return try fixture.host.snapshot
            }, makeCommands: { _, value in [value] })
        let presenting = try fixture.session.attach(owner: NSObject())
        let pending = Task {
            try await presenting.bindAppKit(editors: [
                (NativeHistoryAppKitTextView(), fixture.field), (NativeHistoryAppKitTextView(), delayed),
            ])
        }
        await gate.waitUntilStarted()
        presenting.disconnect()
        gate.resume()
        do {
            _ = try await pending.value
            XCTFail("Disconnected presentation bound fields")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        let other = try fixture.session.attach(owner: NSObject())
        guard case .unexecuted = await other.discardDraft() else {
            XCTFail("Discard acquired authority from a disconnected binding")
            await fixture.close()
            return
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
        other.disconnect()
        let (fresh, restored) = try await fixture.adapter()
        XCTAssertEqual(restored.value, "must survive")
        fresh.disconnect()
        await fixture.close()
    }

    func testDisconnectFromCheckpointNotificationCannotAuthorizeDiscard() async throws {
        _ = NSApplication.shared
        let first = try await NativeFieldTestFixture.open()
        let (previous, adapter) = try await first.adapter()
        try adapter.change("journal", composing: true)
        await first.session.close()
        previous.disconnect()
        let fixture = try await first.reopen()
        let url = try fixture.journalURL()
        let original = try Data(contentsOf: url)
        let presenting = try fixture.session.attach(owner: NSObject())
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .NSUndoManagerCheckpoint, object: presenting.undoManager,
                                          queue: nil) { _ in
            MainActor.assumeIsolated { presenting.disconnect() }
        }
        defer { center.removeObserver(observer) }
        do {
            _ = try await presenting.bindAppKit(editors: [(NativeHistoryAppKitTextView(), fixture.field)])
            XCTFail("Checkpoint observer disconnected the binding")
        } catch let failure as HistoryFailure { XCTAssertEqual(failure.cause, .identityConflict) }
        let other = try fixture.session.attach(owner: NSObject())
        guard case .unexecuted = await other.discardDraft() else {
            XCTFail("The failed binding published removal authority")
            await fixture.close()
            return
        }
        XCTAssertEqual(try Data(contentsOf: url), original)
        other.disconnect()
        await fixture.close()
    }

    func testClosingAnUnchangedFieldDoesNotAskTheHostToEncode() async throws {
        _ = NSApplication.shared
        let fixture = try await NativeFieldTestFixture.open()
        let codec = HistoryCodec<String>(
            identifier: "never", encode: { _ in throw CocoaError(.fileWriteUnknown) },
            decode: { _ in throw CocoaError(.fileReadUnknown) })
        let field = HistoryField<String>(
            id: "title", mappingID: "title.replace", codec: codec, commands: fixture.commands,
            read: { try fixture.host.snapshot }, makeCommands: { _, value in [value] })
        let attachment = try fixture.session.attach(owner: NSObject())
        let editor = NativeHistoryAppKitTextView()
        let binding = try await attachment.bindAppKit(editors: [(editor, field)])
        await fixture.session.close()
        XCTAssertEqual(fixture.session.status.phase, .closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try fixture.journalURL().path))
        withExtendedLifetime(binding) {}
        await fixture.close()
    }
}
#endif
