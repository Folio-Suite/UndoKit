// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import XCTest

@testable import UndoKit

/// The subset of the published journal format needed to identify a prepared Command in tests.
struct DraftJournalTestEvidence: Decodable {
    struct Prepared: Decodable {
        let id: UUID
        let fingerprint: Data
    }

    let prepared: Prepared?
}

@MainActor final class NativeFieldTestHost: MainActorHistoryOperationHandler, HistoryHostLease {
    typealias Command = String
    typealias Effect = String
    typealias State = String
    struct Evidence: Codable {
        let member: UUID
        let undo: String
        let redo: String
    }
    struct Receipt: Codable {
        let accepted: Bool
        let evidence: [Evidence]
    }
    struct Stored: Codable {
        var value = ""
        var revision = 0
        var receipts: [String: Receipt] = [:]
    }
    let directory: URL
    let scope: UUID
    let working: UUID
    var state = Stored()
    private(set) var deliveryCount = 0
    var loseNextReply = false
    var deferOutcomeLookup = false
    var rejectNext = false
    var failReads = false
    var outcomeGate: NativeFieldReadGate?
    var fieldReadGate: NativeFieldReadGate?
    var fieldReadAction: (@MainActor () async -> Void)?
    var closed = false
    var failClose = false
    var delayClose = false
    private var closeWaiter: CheckedContinuation<Void, Never>?
    private var closeStarted: CheckedContinuation<Void, Never>?
    var delayed: Bool { deliveryWaiter != nil }
    private var deliveryWaiter: CheckedContinuation<Void, Never>?
    private var deliveryPaused: XCTestExpectation?
    var snapshot: HistoryFieldSnapshot<String> {
        get throws {
            if failReads { throw CocoaError(.fileReadNoPermission) }
            return HistoryFieldSnapshot(value: state.value, revision: Data(String(state.revision).utf8))
        }
    }
    func readField() async throws -> HistoryFieldSnapshot<String> {
        if let fieldReadGate { await fieldReadGate.pause() }
        await fieldReadAction?()
        return try snapshot
    }
    init(directory: URL, scope: UUID = UUID(), working: UUID = UUID()) {
        self.directory = directory
        self.scope = scope
        self.working = working
    }
    func open(_ mode: HistoryOpenMode) async throws {
        let file = directory.appendingPathComponent("Domain.json")
        if mode == .create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
        } else {
            state = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: file))
        }
        closed = false
    }
    func close() async throws {
        if failClose { throw CocoaError(.fileWriteNoPermission) }
        if delayClose {
            await withCheckedContinuation {
                closeWaiter = $0
                closeStarted?.resume()
                closeStarted = nil
            }
        }
        closed = true
    }
    func waitUntilClose() async {
        if closeWaiter != nil { return }
        await withCheckedContinuation { closeStarted = $0 }
    }
    func resumeClose() {
        delayClose = false
        closeWaiter?.resume()
        closeWaiter = nil
    }
    func operation(capture: @escaping @Sendable (String) -> String = { $0 }) throws -> HistoryOperation<String> {
        try HistoryOperation(
            operation: "native-test.field", commandCodec: .json(), effectCodec: .json(), handler: self,
            fingerprint: { try JSONEncoder().encode($0) }, capture: capture)
    }
    func apply(_ commands: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        if let deliveryPaused {
            self.deliveryPaused = nil
            await withCheckedContinuation {
                deliveryWaiter = $0
                deliveryPaused.fulfill()
            }
        }
        return execute(commands, context: context)
    }
    func undo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        execute(effects, context: context)
    }
    func redo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        execute(effects, context: context)
    }
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<String> {
        if deferOutcomeLookup { return .unresolved }
        if let outcomeGate { await outcomeGate.pause() }
        guard let receipt = state.receipts[key(token)] else { return .rejected }
        return outcome(receipt)
    }
    private func execute(_ values: [(UUID, String)], context: HistoryOperationContext) -> HistoryTypedOutcome<String> {
        deliveryCount += 1
        if let receipt = state.receipts[key(context.token)] { return outcome(receipt) }
        var candidate = state
        var evidence: [Evidence] = []
        let accepted = !rejectNext
        rejectNext = false
        if accepted {
            for (member, value) in values {
                evidence.append(Evidence(member: member, undo: candidate.value, redo: value))
                candidate.value = value
            }
            candidate.revision += 1
        }
        let receipt = Receipt(accepted: accepted, evidence: evidence)
        candidate.receipts[key(context.token)] = receipt
        do {
            try JSONEncoder().encode(candidate).write(
                to: directory.appendingPathComponent("Domain.json"), options: .atomic)
            state = candidate
            if loseNextReply {
                loseNextReply = false
                return .unresolved
            }
            return outcome(receipt)
        } catch { return .unresolved }
    }
    private func key(_ token: HistoryToken) -> String {
        "\(token.scope):\(token.generation):\(token.sequence):\(token.command)"
    }
    private func outcome(_ receipt: Receipt) -> HistoryTypedOutcome<String> {
        receipt.accepted
            ? .accepted(receipt.evidence.map { HistoryTypedEffect(memberID: $0.member, undo: $0.undo, redo: $0.redo) })
            : .rejected
    }
    func pauseDelivery() -> XCTestExpectation {
        let paused = XCTestExpectation(description: "Native prerequisite reached host delivery")
        deliveryPaused = paused
        return paused
    }
    func resume() {
        deliveryPaused = nil
        deliveryWaiter?.resume()
        deliveryWaiter = nil
    }
}

typealias NativeFieldTestAdapter = TestFieldEditor<String>

@MainActor final class TestFieldEditor<Value: Equatable & Sendable>: HistoryNativePlatformAdapter {
    let attachmentID: UUID
    let control = UUID()
    let field: String
    var value: Value
    var composing = false
    var available = true
    let undoManager = UndoManager()
    var retirements: [UUID] = []
    var detached = false
    unowned let session: HistorySession
    init(attachment: HistoryAttachment, field: String, initial: Value) {
        value = initial
        attachmentID = attachment.id
        session = attachment.session
        self.field = field
    }
    func change(_ value: Value, composing: Bool = false) throws {
        guard
            session.nativeCoordinator.beginChange(
                attachment: attachmentID, control: control, field: field, composing: self.composing)
        else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        self.value = value
        self.composing = composing
        session.nativeCoordinator.changed(
            attachment: attachmentID, control: control, field: field, value: value, composing: composing)
    }
    func capture(control: UUID) -> (value: Value, composing: Bool)? {
        control == self.control ? (value, composing) : nil
    }
    func render(field: String, value: Value) { if self.field == field { self.value = value } }
    func publishAvailability() {}
    func liveManager(control: UUID) -> UndoManager? { control == self.control ? undoManager : nil }
    func retire(transaction: UUID) {
        retirements.append(transaction)
        undoManager.removeAllActions()
    }
    func detach() { detached = true }
}

extension TestFieldEditor where Value == String {
    convenience init(attachment: HistoryAttachment, field: String) {
        self.init(attachment: attachment, field: field, initial: "")
    }
}

@MainActor struct NativeFieldTestFixture {
    let root: URL
    let host: NativeFieldTestHost
    let sessions: HistorySessions
    let session: HistorySession
    let commands: HistoryCommands<String>
    let field: HistoryField<String>
    func journalURL(fieldID: String = "title") throws -> URL {
        let name = fieldID.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
        let configuration = try XCTUnwrap(session.configuration)
        return configuration.journalDirectory.appendingPathComponent(host.working.uuidString)
            .appendingPathComponent(host.scope.uuidString).appendingPathComponent(name)
    }
    func replacePreparedFingerprint(with fingerprint: Data) throws {
        let journal = try journalURL()
        let bytes = try Data(contentsOf: journal)
        var entry = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var command = try XCTUnwrap(entry["prepared"] as? [String: Any])
        command["fingerprint"] = fingerprint.base64EncodedString()
        entry["prepared"] = command
        try JSONSerialization.data(withJSONObject: entry, options: .sortedKeys).write(to: journal)
    }
    static func open(
        limits: HistoryLimits = HistoryLimits(), capture: @escaping @Sendable (String) -> String = { $0 }
    ) async throws -> Self {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = try await open(
            host: NativeFieldTestHost(directory: root), mode: .create, limits: limits, capture: capture)
        XCTAssertEqual(fixture.session.status.phase, .ready)
        return fixture
    }
    static func open(
        host: NativeFieldTestHost, mode: HistoryOpenMode, sessions: HistorySessions = HistorySessions(),
        limits: HistoryLimits = HistoryLimits(), capture: @escaping @Sendable (String) -> String = { $0 }
    ) async throws -> Self {
        let root = host.directory
        let operation = try host.operation(capture: capture)
        let configuration = HistorySessionConfiguration(
            historyURL: root.appendingPathComponent("History.sqlite"),
            scope: host.scope, workingIdentity: host.working, mode: mode, limits: limits)
        let session = await sessions.open(configuration: configuration, lease: host, operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let field = HistoryField<String>(
            id: "title", mappingID: "title.replace", codec: .json(), commands: commands,
            read: { try await host.readField() },
            makeCommands: { base, proposed in proposed == base.value ? [] : [proposed] })
        return Self(root: root, host: host, sessions: sessions, session: session, commands: commands, field: field)
    }
    func reopen() async throws -> Self {
        try await Self.open(host: host, mode: .existing, sessions: sessions)
    }
    func adapter(owner: AnyObject = NSObject()) async throws -> (HistoryAttachment, NativeFieldTestAdapter) {
        try await adapter(owner: owner, field: field, initial: "")
    }
    func adapter<Value>(
        owner: AnyObject, field: HistoryField<Value>, initial: Value
    ) async throws -> (HistoryAttachment, TestFieldEditor<Value>) {
        let attachment = try session.attach(owner: owner)
        let adapter = TestFieldEditor(attachment: attachment, field: field.id, initial: initial)
        adapter.value = try await session.nativeCoordinator.register(field)
        attachment.platform = adapter
        session.nativeCoordinator.register(adapter)
        session.nativeCoordinator.restoreTransaction(
            attachment: attachment.id, control: adapter.control, field: field.id)
        return (attachment, adapter)
    }
    func close() async {
        await session.close()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor final class NativeFieldReadGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func pause() async {
        await withCheckedContinuation {
            waiter = $0
            started?.resume()
            started = nil
        }
    }
    func waitUntilStarted() async {
        if waiter != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func resume() {
        waiter?.resume()
        waiter = nil
    }
}
