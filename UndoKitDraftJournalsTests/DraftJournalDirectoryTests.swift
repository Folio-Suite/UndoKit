// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKitDraftJournals
import XCTest

final class DraftJournalDirectoryTests: XCTestCase {
    private enum CodecFailure: Error { case proposed }

    private let working = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let scope = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let generation = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000003")!

    @MainActor func testMissingDirectoryIsAnEmptyOwnerAndDoesNotCreateTheDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = try discover(root)
        XCTAssertEqual(owner.fields, [])
        XCTAssertNil(try owner.read(field: "title"))
        let (handle, restored) = try owner.bind(titleMapping, maxPayloadBytes: 1024, maxMembers: 4) { _ in
            XCTFail("A missing journal must not reach the host codec")
        }
        XCTAssertNil(restored)
        try handle.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testDiscoveryReturnsAllFieldsAndLeavesFormatTwoBytesUntouched() throws {
        try withDirectory { root, directory in
            let title = directory.appendingPathComponent("7469746c65.json")
            let titleBytes = try journal(field: "title")
            try titleBytes.write(to: title)
            let notes = directory.appendingPathComponent("6e6f746573.json")
            let notesBytes = try journal(field: "notes")
            try notesBytes.write(to: notes)

            let owner = try discover(root)
            XCTAssertEqual(owner.fields, ["title", "notes"])
            let recovered = try XCTUnwrap(owner.read(field: "title"))
            XCTAssertEqual(recovered.revision, Data("2".utf8))
            XCTAssertEqual(recovered.proposed, Data("\"edited\"".utf8))
            XCTAssertEqual(recovered.prepared?.id.uuidString, "AAAAAAAA-0000-0000-0000-000000000004")
            XCTAssertEqual(recovered.prepared?.fingerprint, Data("fingerprint".utf8))
            XCTAssertEqual(recovered.prepared?.members.first?.payload.data, Data("member".utf8))
            XCTAssertEqual(try Data(contentsOf: title), titleBytes)
            XCTAssertEqual(try Data(contentsOf: notes), notesBytes)
        }
    }

    @MainActor func testCompatibleBindingDecodesAndRecapturesExactFormatTwoBytes() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title", replacing: ["composing": true, "rejected": true])
            try bytes.write(to: url)

            let (handle, restored) = try discover(root).bind(
                titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                decode: { try JSONDecoder().decode(String.self, from: $0) })
            let draft = try XCTUnwrap(restored)
            XCTAssertEqual(draft.base, "")
            XCTAssertEqual(draft.proposed, "edited")
            XCTAssertEqual(draft.journal.prepared?.id.uuidString, "AAAAAAAA-0000-0000-0000-000000000004")
            try handle.capture(.init(
                base: draft.journal.base, revision: draft.journal.revision, proposed: draft.journal.proposed,
                composing: draft.journal.composing, prepared: draft.journal.prepared, rejected: draft.journal.rejected))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    @MainActor func testFailedCleanupPreservesTheObstructionAndCanBeRetried() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title")
            try bytes.write(to: url)
            let (handle, _) = try discover(root).bind(
                titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                decode: { try JSONDecoder().decode(String.self, from: $0) })

            let parked = root.appendingPathComponent("original.json")
            try FileManager.default.moveItem(at: url, to: parked)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let obstruction = url.appendingPathComponent("unrelated")
            try Data("unrelated".utf8).write(to: obstruction)
            XCTAssertThrowsError(try handle.remove()) { error in
                guard case DraftJournalEntryError.unreadable = error else {
                    return XCTFail("Expected unreadable, got \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: parked), bytes)
            XCTAssertEqual(try Data(contentsOf: obstruction), Data("unrelated".utf8))

            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: parked, to: url)
            try handle.remove()
            try handle.remove()
            XCTAssertNil(try discover(root).read(field: "title"))
        }
    }

    @MainActor func testIncompatibleDeclarationsRefuseBindingBeforeDecoding() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let incompatible: [[String: Any]] = [
                ["mapping": "another.mapping"], ["codec": "another.json"],
                ["configuration": Data("options".utf8).base64EncodedString()], ["version": 2],
            ]
            for entries in incompatible {
                let bytes = try journal(field: "title", replacing: entries)
                try bytes.write(to: url)
                XCTAssertThrowsError(try discover(root).bind(
                    titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                    decode: { _ in XCTFail("Incompatible bytes must not reach the host codec") }
                )) { error in
                    guard case DraftJournalEntryError.compatibility = error else {
                        return XCTFail("Expected compatibility, got \(error)")
                    }
                }
                XCTAssertEqual(try Data(contentsOf: url), bytes)
            }
        }
    }

    @MainActor func testFailureDecodingTheProposalPreservesTheDraftAndHostError() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title")
            try bytes.write(to: url)

            XCTAssertThrowsError(try discover(root).bind(
                titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                decode: { data in
                    if data == Data("\"edited\"".utf8) { throw CodecFailure.proposed }
                    return try JSONDecoder().decode(String.self, from: data)
                }
            )) { error in
                XCTAssertEqual(error as? CodecFailure, .proposed)
            }
            XCTAssertEqual(try Data(contentsOf: url), bytes)

            let (_, restored) = try discover(root).bind(
                titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                decode: { try JSONDecoder().decode(String.self, from: $0) })
            XCTAssertEqual(restored?.proposed, "edited")
            XCTAssertEqual(restored?.journal.prepared?.id.uuidString, "AAAAAAAA-0000-0000-0000-000000000004")
        }
    }

    @MainActor func testRetiringAHandleRevokesCaptureAndRemovalWithoutTouchingTheDraft() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title")
            try bytes.write(to: url)
            let (handle, _) = try discover(root).bind(
                titleMapping, maxPayloadBytes: 1024, maxMembers: 4,
                decode: { try JSONDecoder().decode(String.self, from: $0) })

            handle.retire()
            handle.retire()
            XCTAssertThrowsError(try handle.capture(.init(
                base: Data("\"\"".utf8), revision: Data("2".utf8), proposed: Data("\"new\"".utf8),
                composing: false, prepared: nil, rejected: false)))
            XCTAssertThrowsError(try handle.remove())
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    @MainActor func testOverLimitCaptureLeavesThePreviousEvidenceIntact() async throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title")
            try bytes.write(to: url)
            let (handle, restored) = try discover(root).bind(
                titleMapping, maxPayloadBytes: 32, maxMembers: 1,
                decode: { try JSONDecoder().decode(String.self, from: $0) })
            let draft = try XCTUnwrap(restored?.journal)
            let prepared = try XCTUnwrap(draft.prepared)
            let tooManyMembers = HistoryPreparedEvidence.Command(
                id: prepared.id, fingerprint: prepared.fingerprint, members: prepared.members + prepared.members,
                restorationOrigin: nil, presentation: nil, expectedGeneration: nil)
            let tooManyBytes = HistoryPreparedEvidence.Command(
                id: prepared.id, fingerprint: prepared.fingerprint, members: prepared.members,
                restorationOrigin: nil,
                presentation: .init(family: "test", version: 1, data: Data(count: 32)), expectedGeneration: nil)
            let rejectedCaptures = [
                (Data(count: 33), prepared), (draft.proposed, tooManyMembers), (draft.proposed, tooManyBytes),
            ]
            for (proposal, command) in rejectedCaptures {
                XCTAssertThrowsError(try handle.capture(.init(
                    base: draft.base, revision: draft.revision, proposed: proposal,
                    composing: false, prepared: command, rejected: false
                ))) { error in
                    guard case DraftJournalEntryError.capacity = error else {
                        return XCTFail("Expected capacity, got \(error)")
                    }
                }
                XCTAssertEqual(try Data(contentsOf: url), bytes)
            }
        }
    }

    func testEquivalentFieldSpellingsCannotBypassARequiredDraft() throws {
        try withDirectory { root, directory in
            let composed = directory.appendingPathComponent("c3a9.json")
            let decomposed = directory.appendingPathComponent("65cc81.json")
            let first = try journal(field: "\u{e9}")
            let second = try journal(field: "e\u{301}")
            try first.write(to: composed)
            let discovered = try discover(root)
            XCTAssertThrowsError(try discovered.read(field: "e\u{301}"))
            XCTAssertNotNil(try discovered.read(field: "\u{e9}"))
            try second.write(to: decomposed)
            XCTAssertThrowsError(try discover(root))
            XCTAssertEqual(try Data(contentsOf: composed), first)
            XCTAssertEqual(try Data(contentsOf: decomposed), second)
        }
    }

    func testOneInvalidEntryRefusesTheWholeDirectoryWithoutChangingAnyBytes() throws {
        try withDirectory { root, directory in
            let title = directory.appendingPathComponent("7469746c65.json")
            let titleBytes = try journal(field: "title")
            try titleBytes.write(to: title)
            let notes = directory.appendingPathComponent("6e6f746573.json")
            let misnamed = directory.appendingPathComponent("unexpected.json")
            let invalidEntries: [(URL, Data)] = [
                (notes, Data("{".utf8)),
                (notes, try journal(field: "notes", replacing: ["format": 987])),
                (notes, try journal(field: "notes", replacing: ["scope": generation.uuidString])),
                (notes, try journal(field: "notes", replacing: ["workingIdentity": scope.uuidString])),
                (notes, try journal(field: "notes", replacing: ["generation": scope.uuidString])),
                (notes, try journal(field: "notes", replacing: ["mapping": ""])),
                (notes, try journal(field: "notes", replacing: ["codec": ""])),
                (notes, try journal(field: "notes", replacing: ["version": 0])),
                (misnamed, try journal(field: "notes")),
            ]
            for (url, bytes) in invalidEntries {
                try bytes.write(to: url)
                XCTAssertThrowsError(try discover(root)) { error in
                    guard case DraftJournalEntryError.compatibility = error else {
                        return XCTFail("Expected compatibility, got \(error)")
                    }
                }
                XCTAssertEqual(try Data(contentsOf: title), titleBytes)
                XCTAssertEqual(try Data(contentsOf: url), bytes)
                try FileManager.default.removeItem(at: url)
            }
            XCTAssertEqual(try discover(root).fields, ["title"])
        }
    }

    func testDiscoveryDistinguishesCapacityAndUnreadableEntries() throws {
        try withDirectory { root, directory in
            let url = directory.appendingPathComponent("7469746c65.json")
            let bytes = try journal(field: "title")
            try bytes.write(to: url)
            XCTAssertEqual(try discover(root, maximumBytes: bytes.count).fields, ["title"])
            XCTAssertThrowsError(try discover(root, maximumBytes: bytes.count - 1)) { error in
                guard case DraftJournalEntryError.capacity = error else {
                    return XCTFail("Expected capacity, got \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            XCTAssertThrowsError(try discover(root)) { error in
                guard case DraftJournalEntryError.unreadable = error else {
                    return XCTFail("Expected unreadable, got \(error)")
                }
            }
        }
    }
}

private extension DraftJournalDirectoryTests {
    var titleMapping: DraftFieldMapping {
        DraftFieldMapping(
            field: "title", mapping: "test.mapping", codec: "test.json", configuration: Data(), version: 1)
    }

    func discover(_ root: URL, maximumBytes: Int = 4096) throws -> DraftJournalDirectory {
        try DraftJournalDirectory.discover(
            root: root, workingIdentity: working, scope: scope, generation: generation, maximumBytes: maximumBytes)
    }

    func withDirectory(_ run: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(working.uuidString).appendingPathComponent(scope.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try run(root, directory)
    }

    func journal(field: String, replacing entries: [String: Any] = [:]) throws -> Data {
        let fixture: [String: Any] = [
            "format": 2, "scope": scope.uuidString, "workingIdentity": working.uuidString,
            "generation": generation.uuidString, "field": field, "mapping": "test.mapping",
            "codec": "test.json", "configuration": "",
            "version": 1, "base": "IiI=", "revision": "Mg==", "proposed": "ImVkaXRlZCI=",
            "composing": false, "rejected": false,
            "prepared": [
                "id": "AAAAAAAA-0000-0000-0000-000000000004", "fingerprint": "ZmluZ2VycHJpbnQ=",
                "expectedGeneration": generation.uuidString,
                "restorationOrigin": "AAAAAAAA-0000-0000-0000-000000000006",
                "presentation": ["family": "test.presentation", "version": 2, "data": "bWVtYmVy"],
                "members": [
                    [
                        "id": "AAAAAAAA-0000-0000-0000-000000000005",
                        "payload": ["family": "test", "version": 1, "data": "bWVtYmVy"],
                    ],
                ],
            ],
        ]
        return try JSONSerialization.data(
            withJSONObject: fixture.merging(entries) { _, replacement in replacement }, options: .sortedKeys)
    }
}
