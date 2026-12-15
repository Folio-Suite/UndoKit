// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

// Public consumer. Compile this file alone against the installed Swift interface too.
private struct Revision: Codable, Sendable {
    let text: String
}

private actor Writer: HistoryOperationHandler {
    typealias Command = String
    typealias Effect = Revision

    struct Change: Codable, Sendable {
        let member: UUID
        let before: Revision
        let after: Revision

        var effect: HistoryTypedEffect<Revision> {
            HistoryTypedEffect(memberID: member, undo: before, redo: after)
        }
    }

    struct Document: Codable, Sendable {
        var text = ""
        var receipts: [String: [Change]] = [:]
    }

    private let url: URL
    private(set) var document: Document
    private(set) var deliveries = 0

    init(_ url: URL, existing: Bool) throws {
        self.url = url
        document = existing ? try JSONDecoder().decode(Document.self, from: Data(contentsOf: url)) : Document()
    }

    private func key(_ token: HistoryToken) -> String {
        "\(token.scope)/\(token.generation)/\(token.sequence)/\(token.command)"
    }

    func apply(_ commands: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Revision> {
        deliveries += 1
        let id = key(context.token)
        if let stored = document.receipts[id] { return .accepted(stored.map(\.effect)) }
        var next = document
        let changes = commands.map { member, text in
            let before = Revision(text: next.text)
            next.text = text
            return Change(member: member, before: before, after: Revision(text: text))
        }
        let proposal: HistoryPreparedEffects<Revision>
        do {
            proposal = try prepareEffects(changes.map(\.effect), context: context)
        } catch { return .rejected }
        next.receipts[id] = changes
        do {
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            document = next
            return proposal.outcome
        } catch { return .unresolved }
    }

    func undo(_ effects: [(UUID, Revision)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Revision> {
        await apply(effects.map { ($0.0, $0.1.text) }, context: context)
    }

    func redo(_ effects: [(UUID, Revision)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Revision> {
        await apply(effects.map { ($0.0, $0.1.text) }, context: context)
    }

    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Revision> {
        guard let changes = document.receipts[key(token)] else { return .unresolved }
        return .accepted(changes.map(\.effect))
    }
}

@MainActor private final class WriterLease: HistoryHostLease {
    func open(_ mode: HistoryOpenMode) async throws {}
    func close() async throws {}
}

@MainActor final class HistoryTypedRecoveryTests: XCTestCase {
    func testReopenedReaderReconstructsBothDirectionsWithoutDelivery() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("work.json")
        let owners = HistorySessions()
        let identity = UUID(), scope = UUID()
        func open(_ mode: HistoryOpenMode, writer: Writer) async throws -> (HistorySession, HistoryCommands<String>) {
            let operation = try HistoryOperation(operation: "draft", commandCodec: HistoryCodec<String>.json(),
                effectCodec: .json(), handler: writer, fingerprint: { try JSONEncoder().encode($0) })
            let config = HistorySessionConfiguration(historyURL: folder.appendingPathComponent("History.sqlite"),
                scope: scope, workingIdentity: identity, mode: mode)
            let session = await owners.open(configuration: config, lease: WriterLease(), operations: [operation.erased])
            return (session, try session.commands(for: operation))
        }
        let (initial, commands) = try await open(.create, writer: Writer(url, existing: false))
        guard case .accepted(let first) = await commands.submit("A") else {
            XCTFail("First edit failed")
            return
        }
        let checkpoint = try initial.advanced.createCheckpoint(id: UUID(), name: "A",
            state: HistoryPayload(family: "work", data: Data("A".utf8)))
        guard case .accepted(let second) = await commands.submitGroup(["B", "C"]) else {
            XCTFail("Group failed")
            return
        }
        await initial.close()

        let writer = try Writer(url, existing: true)
        let (reopened, _) = try await open(.existing, writer: writer)
        let reader = reopened.advanced
        let document = await writer.document
        let changes = try XCTUnwrap(document.receipts.values.first { $0.count == 2 })
        let before = try reader.branchPage(.tips, limit: 1).position
        let bytes = try Data(contentsOf: url)
        let forward = try reader.beginRecoveryPlan(from: .checkpoint(checkpoint.id),
                                                    to: .group(second.groupID), using: .acceptedEffects)
        try await check(forward, reader, writer, changes, ["B", "C"])
        let reverse = try reader.beginRecoveryPlan(to: .group(first.groupID), using: .acceptedEffects)
        try await check(reverse, reader, writer, changes, ["B", "A"])
        XCTAssertEqual(try reader.branchPage(.tips, limit: 1).position, before)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let deliveries = await writer.deliveries
        XCTAssertEqual(deliveries, 0)
        await reopened.close()
    }

    private func check(_ plan: HistoryRecoveryPlan, _ reader: HistorySessionAdvanced, _ writer: Writer,
                       _ changes: [Writer.Change], _ expected: [String]) async throws {
        defer { reader.releaseRecoveryPlan(plan) }
        let step = try XCTUnwrap(reader.recoveryPage(plan, limit: 1).steps.first)
        XCTAssertEqual(step.memberCount, 2)
        var preview: [String] = []
        for index in plan.direction == .forward ? [0, 1] : [1, 0] {
            let member = try await writer.recoveryEffect(plan, groupID: step.groupID, ordinal: index, from: reader)
            XCTAssertEqual(member.memberID, changes[index].member)
            XCTAssertEqual(member.ordinal, index)
            preview.append(member.effect.text)
        }
        XCTAssertEqual(preview, expected)
    }
}
