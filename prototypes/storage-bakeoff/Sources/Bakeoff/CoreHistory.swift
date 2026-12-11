// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// The benchmark owns the host for one worker process.
@MainActor private final class Lease: HistoryHostLease {
    func open(_ mode: HistoryOpenMode) async throws {}
    func close() async throws {}
}

@MainActor private final class Handler: MainActorHistoryOperationHandler {
    typealias Command = String
    typealias Effect = String

    let host: BenchHost
    init(_ host: BenchHost) { self.host = host }

    func apply(_ commands: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        deliver(commands, token: context.token)
    }

    func undo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        deliver(effects, token: context.token)
    }

    func redo(_ effects: [(UUID, String)], context: HistoryOperationContext) async -> HistoryTypedOutcome<String> {
        deliver(effects, token: context.token)
    }

    private func deliver(_ changes: [(UUID, String)], token: HistoryToken) -> HistoryTypedOutcome<String> {
        guard changes.count == 1, let (member, value) = changes.first else { return .rejected }
        do { return accepted(try host.apply(token, member: member, value: value)) }
        catch { return .unresolved }
    }

    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<String> {
        guard let receipt = try? host.receipt(token) else { return .unresolved }
        return accepted(receipt)
    }

    private func accepted(_ receipt: BenchReceipt) -> HistoryTypedOutcome<String> {
        .accepted([HistoryTypedEffect(memberID: receipt.member, undo: receipt.before, redo: receipt.after)])
    }
}

@MainActor final class CoreHistory: BenchHistory {
    private let owners: HistorySessions
    private let session: HistorySession
    private let commands: HistoryCommands<String>

    private init(owners: HistorySessions, session: HistorySession, commands: HistoryCommands<String>) {
        self.owners = owners
        self.session = session
        self.commands = commands
    }

    static func open(root: URL, create: Bool, host: BenchHost) async throws -> CoreHistory {
        let owners = HistorySessions()
        let mode: HistoryOpenMode = create ? .create : .existing
        let operation = try HistoryOperation(operation: "replace-value",
            commandCodec: HistoryCodec<String>.json(), effectCodec: .json(),
            handler: Handler(host), fingerprint: benchFingerprint)
        let configuration = HistorySessionConfiguration(historyURL: root.appendingPathComponent("History.sqlite"),
            scope: benchScope, workingIdentity: benchWorking, mode: mode)
        let session = await owners.open(documentURL: root, mode: mode, lease: Lease()) {
            HistorySessionSetup(configuration: configuration, operations: [operation.erased],
                                acceptedTokens: { try host.acceptedTokens($0) })
        }
        guard session.status.phase == .ready else {
            let status = session.status
            await session.close()
            if let issue = status.issue { throw issue }
            throw BenchError("Core Data open: \(status)")
        }
        return try CoreHistory(owners: owners, session: session, commands: session.commands(for: operation))
    }

    var canUndo: Bool { session.status.canUndo }
    var canRedo: Bool { session.status.canRedo }

    func edit(_ value: String) async throws { try requireAcceptance(await commands.submit(value)) }
    func undo() async throws { try requireAcceptance(await session.undo()) }
    func redo() async throws { try requireAcceptance(await session.redo()) }

    func close() async throws {
        await session.close()
        guard session.status.phase == .closed else { throw BenchError("Core Data close: \(session.status)") }
    }

    private func requireAcceptance(_ result: HistorySubmissionResult) throws {
        guard case .accepted = result else { throw BenchError("Core Data operation: \(result)") }
    }
}
