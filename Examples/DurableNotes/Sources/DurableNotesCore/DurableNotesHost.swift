// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// This bounded example has one writer and one atomic JSON file per document.
/// Domain state and authoritative token receipts always commit in the same rename.
actor DurableNotesHost: HistoryOperationHandler {
    typealias Command = NoteChange
    typealias Effect = NoteChange
    struct StoredEffect: Codable {
        let member: UUID
        let undo: NoteChange
        let redo: NoteChange
    }
    struct Receipt: Codable {
        let accepted: Bool
        let effects: [StoredEffect]
    }
    struct State: Codable {
        var scope = UUID()
        var workingIdentity = UUID()
        var generation: UUID?
        var note = Note()
        var receipts: [String: Receipt] = [:]
        var applicationCount = 0
    }
    private let url: URL
    private var state: State
    private var savedBytes: Data
    private var uncertainWrite: Data?
    private var refusedBeforeWrite: HistoryToken?
    private var deliveryCount = 0
    private var rejectNext = false
    private var delayNext = false
    private var delayed: CheckedContinuation<Void, Never>?
    private static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }

    init(url: URL, createIfMissing: Bool = true) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            savedBytes = try Data(contentsOf: url)
            state = try JSONDecoder().decode(State.self, from: savedBytes)
        } else {
            guard createIfMissing else { throw HistoryFailure(.missingHistory, stage: .admission, disposition: .suspended) }
            state = State()
            savedBytes = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try savedBytes.write(to: url, options: Self.writeOptions)
        }
    }
    func identity() -> (scope: UUID, working: UUID) { (state.scope, state.workingIdentity) }
    func bindIfPristine(to generation: UUID) {
        if state.generation == nil { state.generation = generation }
    }

    func openingReceipts() throws -> @Sendable (UUID) throws -> Set<HistoryToken>? {
        var generation = state.generation
        var tokens = Set<HistoryToken>()
        for (key, receipt) in state.receipts {
            let parts = key.split(separator: ":")
            guard parts.count == 4, parts[0] == state.scope.uuidString,
                  let receiptGeneration = UUID(uuidString: String(parts[1])),
                  let sequence = Int64(parts[2]), sequence > 0,
                  let command = UUID(uuidString: String(parts[3])) else { throw Self.conflict }
            if state.generation == nil {
                guard generation == nil || generation == receiptGeneration else { throw Self.conflict }
                generation = receiptGeneration
            }
            if receipt.accepted, generation == receiptGeneration {
                tokens.insert(HistoryToken(scope: state.scope, generation: receiptGeneration,
                                           sequence: sequence, command: command))
            }
        }
        guard generation != nil || (state.note == Note() && state.applicationCount == 0) else { throw Self.conflict }
        state.generation = generation
        return { [generation, tokens] requested in
            guard let generation else { return nil }
            guard generation == requested else { throw Self.conflict }
            return tokens
        }
    }

    func read() -> NotesReadout {
        NotesReadout(note: state.note, receiptCount: state.receipts.count, applicationCount: state.applicationCount, deliveryCount: deliveryCount)
    }
    func rejectNextDelivery() { rejectNext = true }
    func delayNextDelivery() { delayNext = true }
    func resumeDelivery() { delayed?.resume(); delayed = nil }
    func isDeliveryDelayed() -> Bool { delayed != nil }

    func apply(_ commands: [(UUID, NoteChange)], context: HistoryOperationContext) async -> HistoryTypedOutcome<NoteChange> {
        await execute(commands, token: context.token)
    }
    func undo(_ effects: [(UUID, NoteChange)], context: HistoryOperationContext) async -> HistoryTypedOutcome<NoteChange> {
        await execute(effects, token: context.token)
    }
    func redo(_ effects: [(UUID, NoteChange)], context: HistoryOperationContext) async -> HistoryTypedOutcome<NoteChange> {
        await execute(effects, token: context.token)
    }
    private func execute(_ changes: [(UUID, NoteChange)], token: HistoryToken) async -> HistoryTypedOutcome<NoteChange> {
        deliveryCount += 1
        refusedBeforeWrite = token
        guard state.generation == nil || token.generation == state.generation else { return .unresolved }
        let key = Self.key(token)
        if state.receipts[key] != nil { return await outcome(for: token) }
        if delayNext {
            delayNext = false
            await withCheckedContinuation { delayed = $0 }
        }
        var next = state
        var effects: [StoredEffect] = []
        var accepted = !rejectNext
        rejectNext = false
        do {
            for (memberID, change) in changes {
                let prior = change.field == .title ? next.note.title : next.note.body
                guard prior == change.expected, change.replacement.utf8.count <= 32_768 else {
                    accepted = false
                    break
                }
                if change.field == .title { next.note.title = change.replacement }
                else { next.note.body = change.replacement }
                effects.append(StoredEffect(member: memberID,
                    undo: NoteChange(field: change.field, expected: change.replacement, replacement: prior), redo: change))
            }
            if !accepted { next = state; effects = [] }
            let receipt = Receipt(accepted: accepted, effects: effects)
            next.generation = token.generation
            next.receipts[key] = receipt
            if accepted { next.applicationCount += 1 }
            let bytes = try JSONEncoder().encode(next)
            try Self.withCurrentFile(url, matching: savedBytes) { url in
                refusedBeforeWrite = nil
                uncertainWrite = bytes
                try bytes.write(to: url, options: Self.writeOptions)
            }
            savedBytes = bytes
            uncertainWrite = nil
            state = next
            return Self.outcome(receipt)
        } catch { return .unresolved }
    }

    private static var conflict: HistoryFailure {
        HistoryFailure(.identityConflict, stage: .admission, disposition: .suspended)
    }

    private static func withCurrentFile<T>(_ url: URL, matching bytes: Data, _ write: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                guard try Data(contentsOf: url) == bytes else { throw Self.conflict }
                return try write(url)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    func clearHistory(in session: HistorySession) async throws {
        let current = state
        let expected = savedBytes
        let (next, bytes) = try await MainActor.run { [url] in
            try Self.withCurrentFile(url, matching: expected) { url in
                guard session.snapshot.scope == current.scope,
                      session.snapshot.generation == current.generation else { throw Self.conflict }
                var next = current
                let baseline = HistoryPayload(family: "durable-notes.note", data: try JSONEncoder().encode(current.note))
                next.generation = try session.advanced.clearHistory(adopting: baseline)
                let bytes = try JSONEncoder().encode(next)
                try bytes.write(to: url, options: Self.writeOptions)
                return (next, bytes)
            }
        }
        state = next
        savedBytes = bytes
    }

    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<NoteChange> {
        // Only our known preimage or the exact attempted replacement can resolve an uncertain rename.
        do {
            let bytes = try Data(contentsOf: url)
            if bytes != savedBytes {
                guard bytes == uncertainWrite else { return .unresolved }
                state = try JSONDecoder().decode(State.self, from: bytes)
                savedBytes = bytes
                uncertainWrite = nil
            }
            guard state.generation == nil || state.generation == token.generation else { return .unresolved }
            if let receipt = state.receipts[Self.key(token)] { return Self.outcome(receipt) }
            // Only this live writer can prove it refused this token before starting a write.
            return token == refusedBeforeWrite ? .rejected : .unresolved
        } catch { return .unresolved }
    }
    private static func key(_ token: HistoryToken) -> String {
        "\(token.scope):\(token.generation):\(token.sequence):\(token.command)"
    }
    private static func outcome(_ receipt: Receipt) -> HistoryTypedOutcome<NoteChange> {
        guard receipt.accepted else { return .rejected }
        return .accepted(receipt.effects.map {
            HistoryTypedEffect(memberID: $0.member, undo: $0.undo, redo: $0.redo)
        })
    }
}
