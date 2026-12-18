// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

// UTF-16 ranges match AppKit. Visual weight and semantic emphasis are independent.
struct Paragraph: Codable, Equatable, Sendable {
    var text: String
    var bold = IndexSet()
    var emphasis = IndexSet()
    static let fieldID = "p7"
    static let initial = Paragraph(text: "Rain", bold: IndexSet(0..<2), emphasis: IndexSet(integer: 2))
    static let inputLimit = 1_024
    static let payloadLimit = 64 * 1_024

    // Reject invalid run boundaries before assigning attributes during draft recovery.
    static let codec = HistoryCodec<Paragraph>(
        identifier: "paragraph.json.v1",
        encode: { value in
            guard value.valid else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
            return try JSONEncoder().encode(value)
        },
        decode: { bytes in
            let value = try JSONDecoder().decode(Paragraph.self, from: bytes)
            guard value.valid else { throw CocoaError(.fileReadCorruptFile) }
            return value
        })

    var valid: Bool {
        let length = text.utf16.prefix(Self.inputLimit + 1).count
        return length <= Self.inputLimit && text.rangeOfCharacter(from: .newlines) == nil
            && (bold.last ?? -1) < length && (emphasis.last ?? -1) < length
    }
}

struct Page: Codable, Sendable {
    var paragraph = Paragraph.initial
    var flag = false
}
enum Intent: Codable, Sendable {
    case replace(String, Data, Paragraph)
    case toggleFlag
}

@MainActor final class DocumentHost: HistoryHostLease, MainActorHistoryOperationHandler {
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
        // Read-only siblings live in the host file, outside p7’s value and Undo effects.
        var otherParagraphs: [String] = []
        var edits: [Edit] = []
    }
    let root: URL
    var file: URL { root.appendingPathComponent("DocumentHost.json") }
    var record = Record()
    var page: Page { record.edits.last?.after ?? record.initial }
    var revision: Data { Data(record.stamp.uuidString.utf8) }
    var count: Int { record.edits.count }
    var reject = false
    var loseNextReply = false
    init(_ root: URL) { self.root = root }
    func persist() throws { try JSONEncoder().encode(record).write(to: file, options: .atomic) }
    func open(_ mode: HistoryOpenMode) async throws {
        if mode == .existing {
            record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
            guard page.paragraph.valid else { throw CocoaError(.fileReadCorruptFile) }
        } else { try persist() }
    }
    func close() async throws {}
    private func receipt(for token: HistoryToken) -> HistoryTypedOutcome<Page>? {
        record.edits.first { $0.token == token }?.outcome
    }
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Page> {
        receipt(for: token) ?? .rejected
    }
    func apply(_ commands: [(UUID, Intent)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        if let saved = receipt(for: context.token) { return saved }
        guard commands.count == 1, let (id, intent) = commands.first else { return .rejected }
        var next = page
        switch intent {
        case .toggleFlag: next.flag.toggle()
        case .replace(let key, let expected, let value):
            guard key == Paragraph.fieldID, expected == revision, !reject, value.valid else {
                return .rejected
            }
            next.paragraph = value
        }
        return write([(id,next)], context.token)
    }
    func undo(_ effects: [(UUID, Page)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        receipt(for: context.token) ?? write(effects, context.token)
    }
    func redo(_ effects: [(UUID, Page)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Page> {
        receipt(for: context.token) ?? write(effects, context.token)
    }
    private func write(_ effects: [(UUID, Page)], _ token: HistoryToken) -> HistoryTypedOutcome<Page> {
        guard effects.count == 1, let (member, next) = effects.first, next.paragraph.valid else {
            return .rejected
        }
        let entry = Edit(scope: token.scope, generation: token.generation, command: token.command,
                         member: member, sequence: token.sequence, before: page, after: next)
        var copy = record
        copy.edits.append(entry)
        copy.stamp = UUID()
        do {
            try JSONEncoder().encode(copy).write(to: file, options: .atomic)
            record = copy
            // Model a lost reply after saving both the change and its receipt.
            if loseNextReply {
                loseNextReply = false
                return .unresolved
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
                scope: self.record.scope, workingIdentity: self.record.working, mode: mode,
                limits: HistoryLimits(maxPayloadBytes: Paragraph.payloadLimit))
            return HistorySessionSetup(configuration: config, operations: [operation.erased],
                acceptedTokens: { generation in
                    guard accepted.allSatisfy({ $0.generation == generation }) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return accepted
                })
        }
        guard session.status.phase == .ready else {
            if let issue = session.status.issue { throw issue }
            throw CocoaError(.fileReadUnknown)
        }
        return (session, try session.commands(for: operation))
    }
}
