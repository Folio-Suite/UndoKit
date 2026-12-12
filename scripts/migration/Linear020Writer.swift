// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Produce a closed, unpruned document with an edit on either side of the Undo position.
@main @MainActor private enum Linear020Writer {
    static func main() async throws {
        typealias Fixture = Migration020Fixture
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let host = try Fixture.host(in: root)
        try Data("original resource\n".utf8).write(to: host.resourceURL)
        let store = try await HistoryStore.open(at: root.appendingPathComponent("History.sqlite"),
                                                workingIdentity: Fixture.working, mode: .create)
        let engine = try await store.openScope(Fixture.mainScope, mode: .create, host: host)
        for value in 1...130 {
            _ = try Fixture.accepted(await engine.submit(Fixture.command(value, [value])))
        }
        _ = try Fixture.accepted(await engine.undo())
        _ = try Fixture.accepted(await engine.undo())
        guard host.value == 128, host.deliveryCount == 132, engine.snapshot.canUndo, engine.snapshot.canRedo else {
            throw Fixture.FixtureError("Released writer did not retain both directions at edit 128")
        }
        try await store.close()
    }
}
