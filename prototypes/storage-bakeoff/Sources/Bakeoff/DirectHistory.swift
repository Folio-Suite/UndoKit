// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

// Match the versioned binary plist envelope the public typed session puts around JSON.
private struct DirectBenchEnvelope: Codable {
    let codec: String
    let configuration: Data
    let bytes: Data

    static func payload(_ value: String) throws -> HistoryPayload {
        let codec = HistoryCodec<String>.json()
        let envelope = Self(codec: codec.identifier, configuration: codec.configuration, bytes: try codec.encode(value))
        return HistoryPayload(family: "replace-value", data: try PropertyListEncoder().encode(envelope))
    }

    static func value(_ payload: HistoryPayload) throws -> String {
        let codec = HistoryCodec<String>.json()
        let envelope = try PropertyListDecoder().decode(Self.self, from: payload.data)
        guard payload.family == "replace-value", payload.version == 1, envelope.codec == codec.identifier,
              envelope.configuration == codec.configuration else { throw BenchError("Unsupported benchmark payload") }
        return try codec.decode(envelope.bytes)
    }
}

@MainActor private final class DirectBenchHost: HistoryHost {
    let host: BenchHost
    init(_ host: BenchHost) { self.host = host }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        guard delivery.members.count == 1, let member = delivery.members.first else { return .rejected }
        do {
            let receipt = try host.apply(delivery.token, member: member.id, value: DirectBenchEnvelope.value(member.payload))
            return try outcome(receipt)
        } catch { return .unresolved }
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        do {
            guard let receipt = try host.receipt(token) else { return .unresolved }
            return try outcome(receipt)
        } catch { return .unresolved }
    }

    private func outcome(_ receipt: BenchReceipt) throws -> HistoryHostOutcome {
        .accepted([HistoryEffect(memberID: receipt.member, undo: try DirectBenchEnvelope.payload(receipt.before),
                                 redo: try DirectBenchEnvelope.payload(receipt.after))])
    }
}

@MainActor final class DirectHistory: BenchHistory {
    let store: DirectStore
    private init(_ store: DirectStore) { self.store = store }

    static func open(root: URL, create: Bool, host: BenchHost) async throws -> DirectHistory {
        let store = try await DirectStore.open(url: root.appendingPathComponent("History.sqlite"), create: create,
            scope: benchScope, working: benchWorking, host: DirectBenchHost(host), acceptedTokens: host.acceptedTokens)
        guard !store.isSuspended else { throw directCorrupt() }
        return DirectHistory(store)
    }

    var canUndo: Bool { store.canUndo }
    var canRedo: Bool { store.canRedo }

    func edit(_ value: String) async throws {
        let command = HistoryCommand(fingerprint: try benchFingerprint([value]),
            members: [HistoryMember(payload: try DirectBenchEnvelope.payload(value))], expectedGeneration: store.generation)
        try requireAccepted(await store.submit(command))
    }
    func undo() async throws { try requireAccepted(await store.undo()) }
    func redo() async throws { try requireAccepted(await store.redo()) }
    func close() async throws { try store.close() }

    private func requireAccepted(_ result: HistoryResult) throws {
        if case .accepted = result { return }
        if case .failure(let error) = result { throw error }
        throw BenchError("Direct SQLite operation rejected")
    }
}
