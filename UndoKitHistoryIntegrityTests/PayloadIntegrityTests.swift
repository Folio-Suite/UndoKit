// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKitHistoryIntegrity
import XCTest

final class PayloadIntegrityTests: XCTestCase {
    // Captured by compiling HistoryPayloadStorage.digest(_:binding:) from the
    // signed 1.0.0 tag (e77cb09) with the literal payload and action key below.
    func testPublishedDigestsBindBinaryPayloadToTheActionAndDirection() throws {
        let scope = try XCTUnwrap(UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"))
        let command = try XCTUnwrap(UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"))
        let member = try XCTUnwrap(UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC"))
        let value = IntegrityPayload(family: "\u{feff}test\0é", version: 257, bytes: Data([0, 255, 1, 0, 128]))
        let position = try XCTUnwrap(CompensationPlacement(scope: scope, command: command, ordinal: 1, member: member))
        let undo = try XCTUnwrap(Data(base64Encoded: "hAyQ8ysTc9kMmI8MFqFX0+GoBj+/3qVYvB5hAKVunIA="))
        let redo = try XCTUnwrap(Data(base64Encoded: "1RTaSbsT+yEs/MMtwNZPQ9mZVfaoYJbeeOroyYPSNZQ="))
        XCTAssertEqual(value.compensationDigest(at: position, direction: .undo), undo)
        XCTAssertEqual(value.compensationDigest(at: position, direction: .redo), redo)
        for other in [
            CompensationPlacement(scope: member, command: command, ordinal: 1, member: member),
            CompensationPlacement(scope: scope, command: member, ordinal: 1, member: member),
            CompensationPlacement(scope: scope, command: command, ordinal: 0, member: member),
            CompensationPlacement(scope: scope, command: command, ordinal: 1, member: command),
        ] {
            XCTAssertNotEqual(value.compensationDigest(at: try XCTUnwrap(other), direction: .undo), undo)
        }
        XCTAssertNil(CompensationPlacement(scope: scope, command: command, ordinal: -1, member: member))
        XCTAssertNil(CompensationPlacement(scope: scope, command: command, ordinal: 1000, member: member))
        let unbound = try XCTUnwrap(Data(base64Encoded: "RwvtzQyuh7Ieh97bbmh939nQZUrVHs6xeURqnJA+Qcc="))
        XCTAssertEqual(value.presentationDigest, unbound)
        XCTAssertEqual(value.checkpointDigest, unbound)
        XCTAssertFalse(value.matchesLegacyDigest(unbound))
    }
}
