// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

// Throwaway client adapted from #162. Its tiny host saves its own receipts and change count.
import Foundation
@testable import UndoKit

struct Ink: Codable, Equatable, Sendable, CustomStringConvertible {
    var text: String
    var bold: [Int]
    var emphasis: [Int]
    static let start = Ink(text: "Rain", bold: [0,1], emphasis: [2])
    var description: String {
        let display = text.utf8.count < 20 ? text : "\(text.utf8.count)B"
        return "\(display)/b\(bold)/e\(emphasis)"
    }
    // String-only private coordinator transport. The editor never sees this representation.
    var bytes: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try! e.encode(self)
    }
    var wire: String { bytes.base64EncodedString() }
    static func decode(_ wire: String) throws -> Ink {
        guard let data = Data(base64Encoded: wire) else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Ink.self, from: data)
    }
}

struct Page: Codable, Sendable {
    var paragraph = Ink.start
    var flag = false
}
enum Intent: Codable, Sendable {
    case replace(String, Data, Ink)
    case toggleFlag
}

@MainActor final class Paper: HistoryHostLease, MainActorHistoryOperationHandler {
    typealias Command = Intent
    typealias Effect = Page
    struct Edit: Codable {
        let scope, generation, command, member: UUID
        let sequence: Int64
        let before, after: Page
        var token: HistoryToken {
            HistoryToken(scope: scope, generation: generation, sequence: sequence, command: command)
        }
        var outcome: HistoryTypedOutcome<Page> {
            .accepted([HistoryTypedEffect(memberID: member, undo: before, redo: after)])
        }
    }
    struct Record: Codable {
        var working = UUID()
        var scope = UUID()
        var stamp = UUID()
        var initial = Page()
        var edits: [Edit] = []
    }
    let root: URL
    var file: URL { root.appendingPathComponent("Paper.json") }
    var record = Record()
    var page: Page { record.edits.last?.after ?? record.initial }
    var revision: Data { Data(record.stamp.uuidString.utf8) }
    var count: Int { record.edits.count }
    var reject = false
    var interrupt = false
    var calls: [String] = []
    init(_ root: URL) { self.root = root }
    func persist() throws { try JSONEncoder().encode(record).write(to: file, options: .atomic) }
    func open(_ mode: HistoryOpenMode) async throws {
        if mode == .existing {
            record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
        } else { try persist() }
    }
    func close() async throws {}
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Page> {
        calls.append("receipt")
        return record.edits.first { $0.token == token }?.outcome ?? .rejected
    }
    func apply(_ commands: [(UUID, Intent)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        if let saved = record.edits.first(where: { $0.token == context.token }) { return saved.outcome }
        guard commands.count == 1, let (id, intent) = commands.first else { return .rejected }
        var next = page
        switch intent {
        case .toggleFlag: next.flag.toggle(); calls.append("flag")
        case .replace(let key, let expected, let value):
            guard key == "p7", expected == revision, !reject else {
                calls.append("refuse")
                return .rejected
            }
            next.paragraph = value
            calls.append("replace")
        }
        return write([(id,next)], context.token)
    }
    func undo(_ effects: [(UUID, Page)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        calls.append("undo")
        return write(effects, context.token)
    }
    func redo(_ effects: [(UUID, Page)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        calls.append("redo")
        return write(effects, context.token)
    }
    func write(_ effects: [(UUID, Page)], _ token: HistoryToken) -> HistoryTypedOutcome<Page> {
        if let saved = record.edits.first(where: { $0.token == token }) { return saved.outcome }
        guard effects.count == 1, let (member, next) = effects.first else { return .rejected }
        let entry = Edit(scope: token.scope, generation: token.generation, command: token.command,
                         member: member, sequence: token.sequence, before: page, after: next)
        var copy = record
        copy.edits.append(entry)
        copy.stamp = UUID()
        do {
            try JSONEncoder().encode(copy).write(to: file, options: .atomic)
            record = copy
            if interrupt {
                print("stop after atomic host write, before reply | receipt", token.command, "effects", count)
                fflush(nil)
                _exit(0)
            }
            return entry.outcome
        } catch { return .unresolved }
    }
    func connect(_ owners: HistorySessions, mode: HistoryOpenMode) async throws
        -> (HistorySession, HistoryCommands<Intent>) {
        let operation = try HistoryOperation(operation: "paragraph", commandCodec: .json(), effectCodec: .json(),
            handler: self, fingerprint: { value in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return try encoder.encode(value)
            })
        let session = await owners.open(documentURL: root, mode: mode, lease: self) {
            let accepted = Set(self.record.edits.map(\.token))
            let config = HistorySessionConfiguration(historyURL: self.root.appendingPathComponent("History.sqlite"),
                scope: self.record.scope, workingIdentity: self.record.working, mode: mode)
            return HistorySessionSetup(configuration: config, operations: [operation.erased],
                acceptedTokens: { generation in
                    guard accepted.allSatisfy({ $0.generation == generation }) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return accepted
                })
        }
        return (session, try session.commands(for: operation))
    }
}
