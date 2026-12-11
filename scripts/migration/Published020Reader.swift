// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

// Appended to the released consumer's private host and lease by check-020-baseline.py.
@main
struct Published020Reader {
    enum Failure: Error { case opening, state, receipts, undo, redo, closing }

    @MainActor static func main() async {
        do {
            try await verify(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        } catch {
            print("Baseline check failed for \(CommandLine.arguments[1]): \(error)")
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func verify(_ root: URL) async throws {
        let working = UUID(uuidString: "31000000-0000-4000-8000-000000000001")!
        let scope = UUID(uuidString: "31000000-0000-4000-8000-000000000002")!
        let sessions = HistorySessions()
        let lease = ConsumerHostLease(url: root.appendingPathComponent("HostState.json"))
        let session = await sessions.open(documentURL: root, mode: .existing, lease: lease) {
            guard let host = lease.host else { throw Failure.opening }
            let operation = try HistoryOperation(
                operation: "consumer-state", commandCodec: HistoryCodec<String>.json(),
                effectCodec: .json(), handler: host, fingerprint: { try JSONEncoder().encode($0) })
            return HistorySessionSetup(configuration: HistorySessionConfiguration(
                historyURL: root.appendingPathComponent("History.sqlite"), scope: scope,
                workingIdentity: working, mode: .existing), operations: [operation.erased])
        }
        do {
            guard session.status.phase == .ready, let host = lease.host else { throw Failure.opening }
            try await checkGroup(session, host: host, scope: scope)
        } catch {
            await session.close()
            throw error
        }
        await session.close()
        guard session.status.phase == .closed else { throw Failure.closing }
    }

    @MainActor private static func checkGroup(
        _ session: HistorySession, host: DurableHost, scope: UUID
    ) async throws {
        let state = await host.snapshot()
        let identity = try session.advanced.readIdentity()
        let entries = try session.advanced.historyPage(limit: 10).sorted { $0.sequence < $1.sequence }
        guard state.matches("alpha-beta", deliveries: 3), session.snapshot.canUndo, !session.snapshot.canRedo,
              entries.map(\.kind) == [.command, .undo, .redo] else { throw Failure.state }
        for entry in entries {
            let key = "\(scope):\(identity.generation):\(entry.sequence):\(entry.groupID)"
            guard entry.memberCount == 2, state.outcomes[key] != nil else { throw Failure.receipts }
        }

        guard case .accepted = await session.undo() else { throw Failure.undo }
        let undone = await host.snapshot()
        guard undone.matches("", deliveries: 4), session.snapshot.canRedo else { throw Failure.undo }
        guard case .accepted = await session.redo() else { throw Failure.redo }
        let redone = await host.snapshot()
        guard redone.matches("alpha-beta", deliveries: 5), session.snapshot.canUndo,
              !session.snapshot.canRedo else { throw Failure.redo }
    }
}

private extension HostState {
    func matches(_ expected: String, deliveries: Int) -> Bool {
        value == expected && appliedDeliveries == deliveries && appliedMembers == deliveries * 2
            && outcomes.count == deliveries && outcomes.values.allSatisfy { $0.effects.count == 2 }
    }
}
