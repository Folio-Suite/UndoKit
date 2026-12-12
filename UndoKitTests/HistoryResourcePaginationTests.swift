// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryResourcePaginationTests: XCTestCase {
    // One row per page forces a cursor between versions of the same object and another between object keys.
    func testPagesKeepVersionOrderAndCountSharedReferencesAcrossScopes() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await HistoryStore.open(at: directory.appendingPathComponent("History.sqlite"),
            workingIdentity: UUID(), mode: .create, limits: HistoryLimits(maxReadPage: 1))
        let firstHost = try CounterHost(url: directory.appendingPathComponent("first.json"))
        let secondHost = try CounterHost(url: directory.appendingPathComponent("second.json"))
        let first = try await store.openScope(UUID(), mode: .create, host: firstHost)
        let second = try await store.openScope(UUID(), mode: .create, host: secondHost)
        let library = UUID()
        let original = HistoryObjectReference(storeID: library, objectKey: "photo")
        let version = HistoryObjectReference(storeID: library, objectKey: "photo", versionKey: "v1")
        let thumbnail = HistoryObjectReference(storeID: library, objectKey: "thumbnail")
        let unrelated = HistoryObjectReference(storeID: UUID(), objectKey: "photo", versionKey: "v1")
        _ = try first.createCheckpoint(name: "First", state: payload(0), resources: [thumbnail, version])
        _ = try second.createCheckpoint(name: "Second", state: payload(0), resources: [version, unrelated, original])

        let start = try store.requiredObjects(in: library, limit: 1)
        XCTAssertEqual(start.objects.map(\.reference), [original])
        XCTAssertEqual(start.objects.first?.referenceCount, 1)
        XCTAssertEqual(start.nextCursor, original)

        let middle = try store.requiredObjects(in: library, after: XCTUnwrap(start.nextCursor), limit: 1)
        XCTAssertEqual(middle.objects.map(\.reference), [version])
        XCTAssertEqual(middle.objects.first?.referenceCount, 2)
        XCTAssertEqual(middle.nextCursor, version)

        let end = try store.requiredObjects(in: library, after: XCTUnwrap(middle.nextCursor), limit: 1)
        XCTAssertEqual(end.objects.map(\.reference), [thumbnail])
        XCTAssertEqual(end.objects.first?.referenceCount, 1)
        XCTAssertNil(end.nextCursor)
        try await store.close()
    }
}
