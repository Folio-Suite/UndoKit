// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
@testable import UndoKit
import XCTest

/// Used by XCTest and the fresh-process readback after publication.
@MainActor enum Migration020Checks {
    private typealias Fixture = Migration020Fixture

    static var fixtures: URL {
        get throws {
            #if SWIFT_PACKAGE
            let manifest = try XCTUnwrap(
                Bundle.module.url(forResource: "provenance", withExtension: "json",
                                  subdirectory: "Fixtures/migration-0.2.0"))
            #else
            let manifest = try XCTUnwrap(
                Bundle(for: HistoryMigrationTests.self).url(forResource: "provenance", withExtension: "json"))
            #endif
            return manifest.deletingLastPathComponent()
        }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Fixture.FixtureError(message) }
    }

    static func unpackInstalled(_ route: String, to root: URL) throws {
        #if SWIFT_PACKAGE
        let manifest = Bundle.module.url(forResource: "baseline-provenance", withExtension: "json",
                                         subdirectory: "Fixtures/baseline-0.2.0")
        #else
        let manifest = Bundle(for: HistoryMigrationTests.self).url(forResource: "baseline-provenance",
                                                                   withExtension: "json")
        #endif
        let url = try XCTUnwrap(manifest)
        let data = try Data(contentsOf: url)
        let expected = "a297c27740e0d99b037c5695e0a272dcd831890d22ee49c63570109c0c094a80"
        try check(hash(data) == expected, "Installed history manifest changed")
        try unpack(route, fixtures: url.deletingLastPathComponent(), manifestData: data, to: root)
    }

    static func unpack(_ profile: String, fixtures: URL, to root: URL) throws {
        let sealFile = profile == "linear" ? "linear-provenance.json" : "provenance.json"
        let data = try Data(contentsOf: fixtures.appendingPathComponent(sealFile))
        try unpack(profile, fixtures: fixtures, manifestData: data, to: root)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ profile: String, fixtures: URL, manifestData: Data, to root: URL) throws {
        struct Profile: Decodable { let originalsSHA256: [String: String]; let compressedSHA256: String }
        struct Manifest: Decodable { let profiles: [String: Profile] }
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        guard let seal = manifest.profiles[profile] else {
            throw Fixture.FixtureError("Missing fixture provenance")
        }
        let compressed = try Data(contentsOf: fixtures.appendingPathComponent(profile + ".lzfse"))
        try check(hash(compressed) == seal.compressedSHA256, "Fixture file differs from its seal")
        let decoded = try (compressed as NSData).decompressed(using: .lzfse) as Data
        let files = try PropertyListDecoder().decode([String: Data].self, from: decoded)
        try check(files.mapValues(hash) == seal.originalsSHA256, "Published store bytes differ from their seal")
        for (name, bytes) in files {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: path, options: .withoutOverwriting)
        }
    }

    static func assertOriginalsRetired(
        _ files: [String: Data], source: URL,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let manager = FileManager.default
        let root = source.deletingLastPathComponent()
        for (name, data) in files {
            let original = root.appendingPathComponent(name)
            if [
                source.lastPathComponent, source.lastPathComponent + "-wal", source.lastPathComponent + "-shm",
                source.lastPathComponent + "-journal",
            ].contains(name) {
                XCTAssertFalse(manager.fileExists(atPath: original.path), file: file, line: line)
                let archive = source.appendingPathExtension("retired").appendingPathComponent(name)
                XCTAssertEqual(try Data(contentsOf: archive), data, name, file: file, line: line)
            } else {
                XCTAssertEqual(try Data(contentsOf: original), data, name, file: file, line: line)
            }
        }
    }

    static func originalFiles(_ root: URL) throws -> [String: Data] {
        let manager = FileManager.default
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        guard let entries = manager.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw Fixture.FixtureError("Cannot read source artifacts")
        }
        var files = [String: Data]()
        for case let file as URL in entries
        where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let relative = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents.dropFirst(
                base.pathComponents.count)
            files[relative.joined(separator: "/")] = try Data(contentsOf: file)
        }
        return files
    }

    private static func paired(_ store: HistoryStore, scope: UUID, host: PersistenceEvidenceHost) throws {
        try store.validateHostReceipts(for: scope) { generation in
            Set(
                host.receipts.filter { $0.accepted && $0.scope == scope && $0.generation == generation }.map {
                    HistoryToken(
                        scope: $0.scope, generation: $0.generation, sequence: $0.sequence, command: $0.command)
                })
        }
    }

    static func verifySettled(at url: URL, domain: URL) async throws {
        let expected = try JSONDecoder().decode(
            Fixture.Snapshot.self, from: Data(contentsOf: domain.appendingPathComponent("snapshot.json")))
        let store = try await HistoryStore.open(
            at: url, workingIdentity: Fixture.working, mode: .existing, limits: Fixture.limits)
        let host = try Fixture.host(in: domain)
        let other = try Fixture.host(in: domain, foreign: true)
        try paired(store, scope: Fixture.mainScope, host: host)
        try paired(store, scope: Fixture.otherScope, host: other)
        let main = try await store.openScope(Fixture.mainScope, mode: .existing, host: host)
        let foreign = try await store.openScope(Fixture.otherScope, mode: .existing, host: other)
        let observed = try Fixture.snapshot(store, main, foreign)
        try check(observed == expected, "Published scopes changed: expected \(expected), got \(observed)")
        try verifyMaterial(main, checkpointID: expected.main.checkpoints[0])
        let old = host.deliveryCount
        let foreignOld = other.deliveryCount
        for (engine, adapter, command) in [
            (main, host, Fixture.command(12, [12])), (main, host, Fixture.command(20, [41, 93])),
            (foreign, other, Fixture.command(20, [19], generation: expected.foreign.generation)),
        ] {
            guard let original = adapter.receipts.first(where: { $0.command == command.id }) else {
                throw Fixture.FixtureError("Missing original token")
            }
            let replay = try Fixture.accepted(await engine.submit(command))
            try check(
                replay.groupID == command.id
                    && replay.token
                        == HistoryToken(
                            scope: original.scope,
                            generation: original.generation, sequence: original.sequence, command: command.id),
                "Changed retry receipt")
        }
        guard case .failure(let conflict) = await main.submit(Fixture.command(12, [101])),
            conflict.cause == .identityConflict
        else {
            throw Fixture.FixtureError("Conflicting retired fingerprint was accepted")
        }
        try check(await main.submit(Fixture.command(30, [7])) == .rejected, "Rejected outcome was lost")
        try check(
            host.deliveryCount == old && other.deliveryCount == foreignOld, "Existing receipts were redelivered")
        let redo = try Fixture.accepted(await main.redo())
        let undo = try Fixture.accepted(await main.undo())
        let redone = host.receipts.first { $0.command == redo.token.command }
        let undone = host.receipts.first { $0.command == undo.token.command }
        try check(
            redone?.effects.map(\.after) == [41, 93] && undone?.effects.map(\.after) == [41, 15],
            "Changed grouped traversal")
        try check(host.deliveryCount == old + 2 && host.value == 15, "Traversal duplicated a host edit")
        try await store.close()
    }

    private static func verifyMaterial(_ main: HistoryEngine, checkpointID: UUID) throws {
        try check(
            try main.checkpoint(id: checkpointID)?.state == PersistenceEvidenceHost.payload(15),
            "Checkpoint state changed")
        try check(
            try main.presentation(forGroup: Fixture.id(20)) == Fixture.command(20, [41, 93]).presentation,
            "Presentation changed")
        let plan = try main.beginRecoveryPlan(
            from: .checkpoint(checkpointID), to: .group(Fixture.id(20)), using: .acceptedEffects)
        let steps = try main.recoveryPage(plan, limit: 100)
        try check(steps.steps.map(\.groupID) == [Fixture.id(20)], "Incorrect reconstruction interval")
        for (index, value) in [41, 93].enumerated() {
            let material = try main.recoveryMaterial(plan, groupID: Fixture.id(20), ordinal: index)
            try check(
                material.memberID == Fixture.command(20, [41, 93]).members[index].id
                    && material.payload == PersistenceEvidenceHost.payload(value),
                "Reconstruction returned a different member")
        }
        main.releaseRecoveryPlan(plan)
    }

    static func verifyPending(_ profile: String, at url: URL, domain: URL) async throws {
        let store = try await HistoryStore.open(
            at: url, workingIdentity: Fixture.working, mode: .existing, limits: Fixture.limits)
        let host = try Fixture.host(in: domain)
        let previous = host.deliveryCount
        let bytes = try originalFiles(domain)
        let inspected = try store.inspectScope(Fixture.mainScope)
        let hasPending = !["cancelled", "offSettled"].contains(profile)
        try check(inspected.pendingRecoveryCount == (hasPending ? 1 : 0), "Changed \(profile) admission state")
        if ["acceptancePending", "offPending"].contains(profile) {
            let refs = try store.requiredObjects(in: Fixture.resource.storeID, limit: 10).objects
            try check(
                refs.map(\.reference) == [Fixture.resource] && refs.map(\.referenceCount) == [2],
                "Unprotected pending resource")
        }
        try paired(store, scope: Fixture.mainScope, host: host)
        host.hideOutcome = true
        let engine = try await store.openScope(Fixture.mainScope, mode: .existing, host: host)
        let group = Fixture.command(20, [41, 93])
        try await checkRecovered(profile, group: group, engine: engine, host: host)
        try check(
            host.deliveryCount == previous && (try originalFiles(domain)) == bytes, "Recovery overwrote the host")
        if profile == "acceptancePending" || profile == "unresolved" {
            host.hideOutcome = false
            let receipt = try Fixture.accepted(await engine.undo())
            let undone = host.receipts.first { $0.command == receipt.token.command }
            try check(
                undone?.effects.map(\.after) == [41, 0]
                    && undone?.effects.map(\.member) == group.members.reversed().map(\.id), "Partial recovered Undo"
            )
        }
        try await store.close()
    }

    private static func checkRecovered(
        _ profile: String, group: HistoryCommand, engine: HistoryEngine, host: PersistenceEvidenceHost
    ) async throws {
        switch profile {
        case "prepared", "cancelled":
            try check(
                !engine.snapshot.isSuspended && !engine.snapshot.canUndo && host.receipts.isEmpty,
                "Prepared operation became history")
            guard case .failure(let why) = await engine.submit(group), why.cause == .busy else {
                throw Fixture.FixtureError("Cancelled request redelivered")
            }
        case "unresolved", "deliveryStarted":
            try check(
                engine.snapshot.isSuspended && !engine.snapshot.canUndo
                    && (try engine.historyPage(limit: 10)).isEmpty,
                "Missing outcome published a partial group")
            if profile == "unresolved" {
                host.hideOutcome = false
                guard case .accepted = await engine.reconcile() else {
                    throw Fixture.FixtureError("Failed to recover accepted host outcome")
                }
                try check(engine.snapshot.canUndo, "Recovered group was unavailable")
            }
        case "acceptancePending":
            try check(
                !engine.snapshot.isSuspended && engine.snapshot.canUndo
                    && (try engine.historyPage(limit: 10)).map(\.memberCount) == [2],
                "Acceptance evidence did not recover without host effects")
            _ = try Fixture.accepted(await engine.submit(group))
        case "offPending", "offSettled":
            try check(
                !engine.snapshot.canUndo && !engine.snapshot.isSuspended
                    && (try engine.historyPage(limit: 10)).isEmpty,
                "Recording Off became retained history")
            _ = try Fixture.accepted(await engine.submit(group))
        case "rejectionPending":
            try check(
                !engine.snapshot.isSuspended && !engine.snapshot.canUndo
                    && (try engine.historyPage(limit: 10)).isEmpty, "Rejected group became eligible")
            try check(await engine.submit(group) == .rejected, "Original rejection lost")
        default: throw Fixture.FixtureError("Unknown fixture " + profile)
        }
    }
}
