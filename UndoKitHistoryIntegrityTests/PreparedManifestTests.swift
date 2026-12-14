// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UndoKitHistoryIntegrity
import XCTest

final class PreparedManifestTests: XCTestCase {
    // Captured by compiling the unmodified HistoryPreparedManifest.swift from tag 1.0.0
    // (e77cb0969bf62cac0e577af2b0f3a1b15a92c132) with a standalone value/record harness.
    // The harness called prepareManifest with the transactions and members below and
    // printed the operation's persisted bytes as Base64. It did not frame or hash them.
    private let commandFixture = """
        obLD1OX2QSOBIwAAAAAACgECAwQFBgcIAA0AAAEC77u/bWl4AMOp8J+qtQABAgMEBQYHCAkKCwwNDg8QERITFBUW
        FxgZGhscHR4fICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj9AQUJDREVGR0hJSktMTU5PUFFSU1RVVldY
        WVpbXF1eX2BhYmNkZWZnaGlqa2xtbm9wcXJzdHV2d3h5ent8fX5/gIGCg4SFhoeIiYqLjI2Oj5CRkpOUlZaXmJma
        m5ydnp+goaKjpKWmp6ipqqusra6vsLGys7S1tre4ubq7vL2+v8DBwsPExcbHyMnKy8zNzs/Q0dLT1NXW19jZ2tvc
        3d7f4OHi4+Tl5ufo6err7O3u7/Dx8vP09fb3+Pn6+/z9/v//AKGyw9Tl9kEjgSMAAAAAAAsAAAAAAAAAAQADAAAAAGXMgSin
        SuWoT10mDmPZ86horNbfYOv+EIiuaA1kqBypV9EM
        """
    private let redoFixture = """
        obLD1OX2QSOBIwAAAAAACwAAAAAAAAABAAMAAAAAZcyBLXMGQ8K89d/DklTYDQCzT3jCrClzA3JXQhQIv8E6xaU=
        """
    private let sequence: Int64 = 0x0102_0304_0506_0708

    private var members: [PreparedManifest.Member] {
        [
            .init(id: id("A"), version: sequence, family: "\u{FEFF}mix\0é🪵",
                  payload: Data((0...255).map(UInt8.init) + [0xFF, 0x00])),
            .init(id: id("B"), version: 1, family: "e\u{0301}", payload: Data()),
        ]
    }

    func testMatchesTaggedWriterAndReturnsOrderedIdentities() throws {
        let command = transaction()
        let bytes = try taggedCommand()
        XCTAssertEqual(try PreparedManifest.encode(members, for: command), bytes)
        XCTAssertEqual(try PreparedManifest.verify(bytes, for: command), [id("A"), id("B")])

        let redo = transaction(kind: .redo, recordsAction: false, memberCount: 1)
        let redoBytes = try XCTUnwrap(Data(base64Encoded: redoFixture))
        XCTAssertEqual(try PreparedManifest.encode([members[1]], for: redo), redoBytes)
        // A Foundation Data slice can have a nonzero startIndex.
        let offsetBytes = (Data([42]) + redoBytes).dropFirst()
        XCTAssertEqual(try PreparedManifest.verify(offsetBytes, for: redo), [id("B")])
    }

    func testBindsEveryTransactionField() throws {
        let bytes = try taggedCommand()
        for (field, changed) in [
            ("scope", transaction(scope: id("4"))),
            ("generation", transaction(generation: id("4"))),
            ("sequence", transaction(sequence: 73)),
            ("command", transaction(command: id("4"))),
            ("delivery kind", transaction(kind: .undo)),
            ("recording choice", transaction(recordsAction: false)),
            ("member count", transaction(memberCount: 1)),
        ] {
            XCTAssertThrowsError(try PreparedManifest.verify(bytes, for: changed), field)
        }
    }

    func testRejectsReorderedOrChangedBodyAndInvalidDigest() throws {
        let bytes = try taggedCommand()
        let body = bytes.dropLast(32)
        let firstMemberLength = 301
        let digest = bytes.suffix(32)
        var changedIdentity = bytes
        changedIdentity[15] ^= 1
        var changedDigest = bytes
        changedDigest[changedDigest.count - 1] ^= 1
        for (name, corrupted) in [
            ("reordered", body.dropFirst(firstMemberLength) + body.prefix(firstMemberLength) + digest),
            ("changed member", changedIdentity),
            ("corrupt digest", changedDigest),
            ("truncated", bytes.dropLast()),
            ("trailing", bytes + Data([0])),
        ] {
            XCTAssertThrowsError(try PreparedManifest.verify(corrupted, for: transaction()), name)
        }
    }

    func testRejectsMalformedFramingEvenWithMatchingDigest() throws {
        let body = try taggedCommand().dropLast(32)
        var duplicated = body
        duplicated.replaceSubrange(301..<317, with: body.prefix(16))
        var zeroVersion = body
        zeroVersion.replaceSubrange(16..<24, with: repeatElement(UInt8(0), count: 8))
        var zeroFamilyLength = body
        zeroFamilyLength[25] = 0
        var oversizedFamily = body
        oversizedFamily[24] = 1
        var invalidPayloadLength = body
        invalidPayloadLength[26] = 0xFF
        var invalidUTF8 = body
        invalidUTF8[30] = 0xFF

        for (name, corrupted) in [
            ("duplicate member", duplicated),
            ("zero version", zeroVersion),
            ("empty family", zeroFamilyLength),
            ("oversized family", oversizedFamily),
            ("invalid payload length", invalidPayloadLength),
            ("invalid UTF-8", invalidUTF8),
            ("short data", body.dropLast()),
            ("trailing data", body + Data([0])),
        ] {
            XCTAssertThrowsError(try PreparedManifest.verify(sign(corrupted, memberCount: 2), for: transaction()), name)
        }
    }

    func testEnforcesPublishedBounds() throws {
        let byteLimit = 64 * 1024 * 1024
        let payload = Data(repeating: 0xAB, count: byteLimit / 2)
        let limitMembers = [
            PreparedManifest.Member(id: id("A"), version: .max, family: String(repeating: "é", count: 128),
                                    payload: payload),
            PreparedManifest.Member(id: id("B"), version: 1, family: "x", payload: payload),
        ]
        let bytes = try PreparedManifest.encode(limitMembers, for: transaction())
        XCTAssertEqual(try PreparedManifest.verify(bytes, for: transaction()), [id("A"), id("B")])

        let oversized = PreparedManifest.Member(id: id("B"), version: 1, family: "x", payload: payload + Data([0]))
        XCTAssertThrowsError(try PreparedManifest.encode([limitMembers[0], oversized], for: transaction()))
        var oversizedBody = bytes.dropLast(32)
        let secondPayloadLength = 30 + 256 + payload.count + 26
        oversizedBody[secondPayloadLength + 3] = 1
        oversizedBody.append(0)
        XCTAssertThrowsError(try PreparedManifest.verify(sign(oversizedBody, memberCount: 2), for: transaction()))

        let maximumIDs = (0..<1_000).map { id(String(format: "%X", $0)) }
        let maximumGroup = maximumIDs.map { PreparedManifest.Member(id: $0, version: 1, family: "x", payload: Data()) }
        let maxTransaction = transaction(memberCount: 1_000)
        let group = try PreparedManifest.encode(maximumGroup, for: maxTransaction)
        XCTAssertEqual(try PreparedManifest.verify(group, for: maxTransaction), maximumIDs)
        let oversizedGroup = transaction(memberCount: 1_001)
        XCTAssertThrowsError(try PreparedManifest.encode(maximumGroup + [oversized], for: oversizedGroup))
        XCTAssertThrowsError(try PreparedManifest.verify(group, for: oversizedGroup))
        XCTAssertThrowsError(try PreparedManifest.encode([], for: transaction(memberCount: 0)))
        XCTAssertThrowsError(try PreparedManifest.encode([members[0]], for: transaction()))
        XCTAssertThrowsError(try PreparedManifest.encode([members[0], members[0]], for: transaction()))
    }

    private func taggedCommand() throws -> Data {
        try XCTUnwrap(Data(base64Encoded: commandFixture, options: .ignoreUnknownCharacters))
    }

    private func id(_ suffix: String) -> UUID {
        let zeros = String(repeating: "0", count: 12 - suffix.count)
        return UUID(uuidString: "A1B2C3D4-E5F6-4123-8123-\(zeros)\(suffix)")!
    }

    private func transaction(scope: UUID? = nil, generation: UUID? = nil, sequence: Int64? = nil,
                             command: UUID? = nil, kind: PreparedManifest.DeliveryKind = .command,
                             recordsAction: Bool = true, memberCount: Int64 = 2) -> PreparedManifest.Transaction {
        PreparedManifest.Transaction(scope: scope ?? id("1"), generation: generation ?? id("2"),
                                     sequence: sequence ?? self.sequence, command: command ?? id("3"),
                                     kind: kind, recordsAction: recordsAction, memberCount: memberCount)
    }

    private func sign(_ malformedBody: Data, memberCount: Int) -> Data {
        let taggedBinding = "A1B2C3D4-E5F6-4123-8123-000000000001:A1B2C3D4-E5F6-4123-8123-000000000002:" +
            "72623859790382856:A1B2C3D4-E5F6-4123-8123-000000000003:command:true:\(memberCount)"
        var hash = SHA256()
        hash.update(data: Data(taggedBinding.utf8))
        hash.update(data: malformedBody)
        return malformedBody + Data(hash.finalize())
    }
}
