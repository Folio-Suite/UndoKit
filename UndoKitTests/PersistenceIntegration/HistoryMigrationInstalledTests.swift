// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

@MainActor final class HistoryMigrationInstalledTests: XCTestCase {
    private let working = UUID(uuidString: "31000000-0000-4000-8000-000000000001")!
    private let scope = UUID(uuidString: "31000000-0000-4000-8000-000000000002")!

    func testInstalledHistoriesMigrateWithTheirOriginalHostState() async throws {
        for route in ["mac-shared", "mac-embedded", "mac-export", "ipad-17.5"] {
            let root = try testDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let legacy = root.appendingPathComponent("Legacy", isDirectory: true)
            try Migration020Checks.unpackInstalled(route, to: legacy)
            let source = legacy.appendingPathComponent("History.sqlite")
            let destination = root.appendingPathComponent("Current.sqlite")
            let state = legacy.appendingPathComponent("HostState.json")
            let originals = try Migration020Checks.originalFiles(legacy)
            try await HistoryStore.migrate(from: source, to: destination, workingIdentity: working)
            try Migration020Checks.assertOriginalsRetired(originals, source: source)
            for stage in Stage.allCases {
                try await exercise(destination, state: state, route: route, stage: stage)
            }
        }
    }

    private enum Stage: Int, CaseIterable {
        case migrated = 3
        case undone = 4
        case redone = 5
    }

    private func exercise(_ url: URL, state: URL, route: String, stage: Stage) async throws {
        let sessions = HistorySessions()
        let lease = ConsumerHostLease(url: state)
        let configuration = HistorySessionConfiguration(
            historyURL: url, scope: scope, workingIdentity: working, mode: .existing)
        let session = await sessions.open(documentURL: url.deletingLastPathComponent(), mode: .existing, lease: lease) {
            let operation = try HistoryOperation(
                operation: "consumer-state", commandCodec: HistoryCodec<String>.json(), effectCodec: .json(),
                handler: XCTUnwrap(lease.host), fingerprint: { try JSONEncoder().encode($0) })
            return HistorySessionSetup(configuration: configuration, operations: [operation.erased])
        }
        do {
            XCTAssertEqual(session.status.phase, .ready, route)
            let host = try XCTUnwrap(lease.host)
            try await verify(session, host: host, stage: stage, route: route)
            switch stage {
            case .migrated:
                guard case .accepted = await session.undo() else {
                    throw Migration020Fixture.FixtureError("Grouped Undo failed for \(route)")
                }
                try await verify(session, host: host, stage: .undone, route: route)
            case .undone:
                guard case .accepted = await session.redo() else {
                    throw Migration020Fixture.FixtureError("Grouped Redo failed for \(route)")
                }
                try await verify(session, host: host, stage: .redone, route: route)
            case .redone:
                break
            }
        } catch {
            await session.close()
            throw error
        }
        await session.close()
        XCTAssertEqual(session.status.phase, .closed, route)
    }

    private func verify(_ session: HistorySession, host: DurableHost, stage: Stage, route: String) async throws {
        let deliveries = stage.rawValue
        let state = await host.snapshot()
        let identity = try session.advanced.readIdentity()
        let entries = try session.advanced.historyPage(limit: 10).sorted { $0.sequence < $1.sequence }
        XCTAssertEqual(entries.map(\.kind), Array([.command, .undo, .redo, .undo, .redo].prefix(deliveries)), route)
        XCTAssertEqual(state.value, stage == .undone ? "" : "alpha-beta", route)
        XCTAssertEqual(session.snapshot.canUndo, stage != .undone, route)
        XCTAssertEqual(session.snapshot.canRedo, stage == .undone, route)
        XCTAssertEqual(state.appliedDeliveries, deliveries, route)
        XCTAssertEqual(state.appliedMembers, deliveries * 2, route)
        XCTAssertEqual(state.outcomes.count, deliveries, route)
        var receipts = [StoredOutcome]()
        for entry in entries {
            let token = HistoryToken(scope: scope, generation: identity.generation,
                                     sequence: entry.sequence, command: entry.groupID)
            XCTAssertEqual(entry.memberCount, 2, route)
            let receipt = try XCTUnwrap(state.outcomes[DurableHost.key(token)], route)
            XCTAssertEqual(receipt.effects.count, 2, route)
            receipts.append(receipt)
        }
        // New Undo and Redo must preserve the released member identities, order and effect bytes.
        XCTAssertEqual(Array(receipts.dropFirst(3)), Array(receipts.dropFirst().prefix(deliveries - 3)), route)
    }
}

// The installed consumer stores UTF-8 effects inside its JSON receipts.
private struct StoredEffect: Codable, Equatable {
    var memberID: UUID
    var undo: Data
    var redo: Data
}

private struct StoredOutcome: Codable, Equatable {
    var effects: [StoredEffect]
}

private struct HostState: Codable {
    var value = ""
    var outcomes: [String: StoredOutcome] = [:]
    var appliedDeliveries = 0
    var appliedMembers = 0
}

/// Independent host with durable domain state and authoritative token receipts.
private actor DurableHost: HistoryOperationHandler {
    typealias Command = String
    typealias Effect = String
    private let url: URL
    private var state: HostState

    init(url: URL, mode: HistoryOpenMode) throws {
        self.url = url
        guard mode == .existing else { throw Migration020Fixture.FixtureError("Expected an installed history") }
        state = try JSONDecoder().decode(HostState.self, from: Data(contentsOf: url))
    }

    func apply(_ commands: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        execute(commands, token: context.token)
    }
    func undo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        execute(effects, token: context.token)
    }
    func redo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        execute(effects, token: context.token)
    }
    private func execute(_ changes: [(UUID, String)], token: HistoryToken) -> HistoryTypedOutcome<String> {
        let key = Self.key(token)
        if let prior = state.outcomes[key] { return Self.outcome(prior) }

        var next = state
        var effects: [StoredEffect] = []
        for (memberID, target) in changes {
            let previous = next.value
            next.value = target
            effects.append(StoredEffect(memberID: memberID,
                                        undo: Data(previous.utf8), redo: Data(target.utf8)))
        }
        next.appliedDeliveries += 1
        next.appliedMembers += changes.count
        let receipt = StoredOutcome(effects: effects)
        next.outcomes[key] = receipt
        do {
            let bytes = try JSONEncoder().encode(next)
            try bytes.write(to: url, options: .atomic)
            state = next
            return Self.outcome(receipt)
        } catch {
            return .unresolved
        }
    }

    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<String> {
        guard let receipt = state.outcomes[Self.key(token)] else { return .rejected }
        return Self.outcome(receipt)
    }

    func snapshot() -> HostState { state }

    static func key(_ token: HistoryToken) -> String {
        "\(token.scope.uuidString):\(token.generation.uuidString):\(token.sequence):\(token.command.uuidString)"
    }

    private static func outcome(_ stored: StoredOutcome) -> HistoryTypedOutcome<String> {
        var effects = [HistoryTypedEffect<String>]()
        for effect in stored.effects {
            guard let undo = String(data: effect.undo, encoding: .utf8),
                  let redo = String(data: effect.redo, encoding: .utf8) else { return .unresolved }
            effects.append(HistoryTypedEffect(memberID: effect.memberID, undo: undo, redo: redo))
        }
        return .accepted(effects)
    }
}

@MainActor private final class ConsumerHostLease: HistoryHostLease {
    let url: URL
    var host: DurableHost?
    init(url: URL) { self.url = url }
    func open(_ mode: HistoryOpenMode) async throws { host = try DurableHost(url: url, mode: mode) }
    func close() async throws { host = nil }
}
