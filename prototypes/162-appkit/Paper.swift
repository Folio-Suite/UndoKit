// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

struct Intent: Codable, Sendable {
    let revision: Int
    let value: Ink
}

@MainActor final class Paper: HistoryHostLease, MainActorHistoryOperationHandler {
    typealias Command = Intent
    typealias Effect = Ink

    struct Edit: Codable {
        let scope, generation, command, member: UUID
        let sequence: Int64
        let before, after: Ink
        var token: HistoryToken {
            HistoryToken(scope: scope, generation: generation, sequence: sequence, command: command)
        }
        var outcome: HistoryTypedOutcome<Ink> {
            .accepted([HistoryTypedEffect(memberID: member, undo: before, redo: after)])
        }
    }
    let root: URL
    var file: URL { root.appendingPathComponent("Paper.json") }
    var edits = [Edit]()
    var value: Ink { edits.last?.after ?? .start }
    var revision: Int { edits.count }
    init(_ root: URL) { self.root = root }
    func open(_ mode: HistoryOpenMode) async throws {
        if mode == .existing {
            edits = try JSONDecoder().decode([Edit].self, from: Data(contentsOf: file))
        }
    }
    func close() async throws {}
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Ink> {
        edits.first { $0.token == token }?.outcome ?? .unresolved
    }
    func apply(_ commands: [(UUID, Intent)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Ink> {
        if let saved = edits.first(where: { $0.token == context.token }) { return saved.outcome }
        guard commands.count == 1, let (member, intent) = commands.first,
              intent.revision == revision else { return .rejected }
        return write([(member, intent.value)], context.token)
    }
    func undo(_ effects: [(UUID, Ink)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Ink> {
        write(effects, context.token)
    }
    func redo(_ effects: [(UUID, Ink)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Ink> {
        write(effects, context.token)
    }
    func write(_ effects: [(UUID, Ink)], _ token: HistoryToken) -> HistoryTypedOutcome<Ink> {
        if let saved = edits.first(where: { $0.token == token }) { return saved.outcome }
        guard effects.count == 1, let (member, next) = effects.first else { return .rejected }
        let entry = Edit(scope: token.scope, generation: token.generation, command: token.command,
                         member: member, sequence: token.sequence, before: value, after: next)
        do {
            try JSONEncoder().encode(edits + [entry]).write(to: file, options: .atomic)
            edits.append(entry)
            return entry.outcome
        } catch { return .unresolved }
    }
    func connect(_ owners: HistorySessions, scope: UUID, working: UUID, mode: HistoryOpenMode) async throws
        -> (HistorySession, HistoryCommands<Intent>) {
        let operation = try HistoryOperation(operation: "style", commandCodec: .json(), effectCodec: .json(),
            handler: self, fingerprint: { value in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return try encoder.encode(value)
            })
        let session = await owners.open(documentURL: root, mode: mode, lease: self) {
            let accepted = Set(self.edits.map(\.token))
            let config = HistorySessionConfiguration(historyURL: self.root.appendingPathComponent("History.sqlite"),
                scope: scope, workingIdentity: working, mode: mode)
            return HistorySessionSetup(configuration: config, operations: [operation.erased],
                acceptedTokens: { generation in
                    guard accepted.allSatisfy({ $0.generation == generation }) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return accepted
                })
        }
        print("session", mode, session.status.phase, "revision", revision, value)
        return (session, try session.commands(for: operation))
    }
}
