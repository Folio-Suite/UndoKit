// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
@testable import UndoKit
import XCTest

@MainActor final class HistoryTransferredStoreTests: XCTestCase {
    func testCheckpointedStoreTransferredWithoutSidecarsPreservesHistory() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let identity = UUID()
        let original = root.appendingPathComponent("Original.sqlite")
        let store = try await HistoryStore.open(at: original, workingIdentity: identity, mode: .create)
        let expected = store.storeIdentity
        try await store.close()
        let bytes = try Data(contentsOf: original)
        // SQLite header bytes 18 and 19 identify WAL read/write versions.
        XCTAssertEqual(Array(bytes[18...19]), [2, 2])
        let wal = URL(fileURLWithPath: original.path + "-wal")
        if files.fileExists(atPath: wal.path) { XCTAssertTrue(try Data(contentsOf: wal).isEmpty) }
        let received = root.appendingPathComponent("Received.sqlite")
        try bytes.write(to: received, options: .withoutOverwriting)
        let reader = try await HistoryStore.open(
            at: received, workingIdentity: identity, mode: .existing, access: .readOnly)
        XCTAssertEqual(reader.storeIdentity, expected)
        try await reader.close()
        XCTAssertEqual(try Data(contentsOf: received), bytes)
        for suffix in ["-wal", "-shm", "-journal", ".owner"] {
            XCTAssertFalse(files.fileExists(atPath: received.path + suffix))
        }
        let writer = try await HistoryStore.open(at: received, workingIdentity: identity, mode: .existing)
        XCTAssertEqual(writer.storeIdentity, expected)
        try await writer.close()
    }
}
