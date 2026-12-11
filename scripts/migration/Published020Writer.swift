// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation
import UndoKit

@main @MainActor private enum Published020Writer {
    typealias Fixture = Migration020Fixture
    static func main() async throws {
        let profile = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let host = try Fixture.host(in: root)
        try Data("original resource\n".utf8).write(to: host.resourceURL)
        if profile == "finish-prepared" {
            let existing = try await HistoryStore.open(
                at: root.appendingPathComponent("History.sqlite"),
                workingIdentity: Fixture.working, mode: .existing, limits: Fixture.limits)
            let session = try await existing.openScope(Fixture.mainScope, mode: .existing, host: host)
            guard !session.snapshot.isSuspended, host.deliveryCount == 0 else {
                throw Fixture.FixtureError("Cancelled preparation was delivered")
            }
            try await existing.close()
            return
        }
        let store = try await HistoryStore.open(
            at: root.appendingPathComponent("History.sqlite"),
            workingIdentity: Fixture.working, mode: .create, limits: Fixture.limits)
        let engine = try await store.openScope(Fixture.mainScope, mode: .create, host: host)
        if profile == "settled" {
            for n in 11...15 {
                _ = try Fixture.accepted(await engine.submit(Fixture.command(n, [n])))
            }
            _ = try engine.holdDetail(from: Fixture.id(11), through: Fixture.id(11), id: Fixture.id(80))
            let checkpoint = try engine.createCheckpoint(
                name: "15", state: PersistenceEvidenceHost.payload(15),
                resources: [Fixture.resource])
            _ = try engine.holdState(checkpoint.id, id: Fixture.id(81))
            let pruned = try engine.consolidateHistory(
                through: checkpoint.id, policy: .init(targetDetailedGroups: 0))
            guard pruned.removedGroups > 0 else { throw Fixture.FixtureError("Fixture failed to prune") }
            _ = try Fixture.accepted(await engine.submit(Fixture.command(20, [41, 93])))
            _ = try Fixture.accepted(await engine.undo())
            _ = try Fixture.accepted(await engine.redo())
            _ = try Fixture.accepted(await engine.undo())
            host.rejectNext = true
            guard await engine.submit(Fixture.command(30, [7])) == .rejected else {
                throw Fixture.FixtureError("Missing rejection")
            }
            let otherHost = try Fixture.host(in: root, foreign: true)
            try Data("other resource\n".utf8).write(to: otherHost.resourceURL)
            let other = try await store.openScope(Fixture.otherScope, mode: .create, host: otherHost)
            _ = try Fixture.accepted(await other.submit(Fixture.command(90, [1])))
            let generation = try other.clearHistory(
                adopting: PersistenceEvidenceHost.payload(1), resources: [Fixture.resource])
            _ = try Fixture.accepted(await other.submit(Fixture.command(20, [19], generation: generation)))
            let snapshot = try Fixture.snapshot(store, engine, other)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(snapshot).write(to: root.appendingPathComponent("snapshot.json"), options: .atomic)
            _exit(75)  // Leave the actual committed WAL and SHM in place for migration.
        }

        if profile.hasPrefix("off") { try engine.setRecording(.off) }
        if profile == "rejectionPending" { host.rejectNext = true }
        if profile == "unresolved" { host.hideOutcome = true }
        let wanted = profile == "offPending" ? "acceptancePending" : profile
        let observer = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave,
            object: nil, queue: nil
        ) { event in
            let updated = event.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? []
            let inserted = event.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> ?? []
            if updated.union(inserted).contains(where: { row in
                row.entity.name == "HistoryTransactionRecord" && row.value(forKey: "stage") as? String == wanted
            }) {
                _exit(75)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        _ = try Fixture.accepted(await engine.submit(Fixture.command(20, [41, 93])))
        guard profile == "offSettled" else { throw Fixture.FixtureError("Missed interruption for " + profile) }
        try await store.close()
    }
}
