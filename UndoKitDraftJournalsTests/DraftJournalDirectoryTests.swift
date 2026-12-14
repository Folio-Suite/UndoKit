// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKitDraftJournals
import XCTest

final class DraftJournalDirectoryTests: XCTestCase {
    private let working = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let scope = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let generation = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000003")!

    func testMissingDirectoryIsAnEmptyOwnerAndDoesNotCreateTheDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let owner = try discover(root)
        XCTAssertEqual(owner.fields, [])
        XCTAssertNil(try owner.read(field: "title"))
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

    private func discover(_ root: URL, maximumBytes: Int = 4096) throws -> DraftJournalDirectory {
        try DraftJournalDirectory.discover(
            root: root, workingIdentity: working, scope: scope, generation: generation, maximumBytes: maximumBytes)
    }

    private func withDirectory(_ run: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(working.uuidString).appendingPathComponent(scope.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try run(root, directory)
    }

    private func journal(field: String, replacing entries: [String: Any] = [:]) throws -> Data {
        let fixture: [String: Any] = [
            "format": 2, "scope": scope.uuidString, "workingIdentity": working.uuidString,
            "generation": generation.uuidString, "field": field, "mapping": "test.mapping",
            "codec": "test.json", "configuration": "",
            "version": 1, "base": "IiI=", "revision": "Mg==", "proposed": "ImVkaXRlZCI=",
            "composing": false, "rejected": false,
            "prepared": [
                "id": "AAAAAAAA-0000-0000-0000-000000000004", "fingerprint": "ZmluZ2VycHJpbnQ=",
                "members": [
                    [
                        "id": "AAAAAAAA-0000-0000-0000-000000000005",
                        "payload": ["family": "test", "version": 1, "data": "bWVtYmVy"],
                    ],
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: fixture.merging(entries) { _, replacement in replacement })
    }
}
