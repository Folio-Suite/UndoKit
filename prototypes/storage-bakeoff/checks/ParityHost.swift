// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import UndoKit

struct ParityError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func requireParity(_ passed: Bool, _ message: String) throws {
    if !passed { throw ParityError(message) }
}

/// A domain file belongs to the host. Its values and exact receipts share an atomic replacement.
@MainActor final class ParityHost: HistoryHost {
    struct Member: Codable { let id: UUID; let before: Int; let after: Int }
    struct Receipt: Codable {
        let scope: UUID
        let generation: UUID
        let command: UUID
        let sequence: Int64
        let accepted: Bool
        let members: [Member]
        var token: HistoryToken { HistoryToken(scope: scope, generation: generation, sequence: sequence, command: command) }
    }
    struct Document: Codable {
        var value = 0
        var receipts: [Receipt] = []
    }

    static let family = "\u{feff}e\u{301}\0undo-🍎"
    let url: URL
    let resource: HistoryObjectReference
    private(set) var original: Data?
    private(set) var document: Document
    var additionalResources: [HistoryObjectReference] = []
    var deliveries = 0
    var lookups = 0
    var fullOutcomeAvailable = true
    var rejectNext = false
    var hideNextResponse = false
    var stopAfterDomainCommit = false
    var pauseInDelivery = false
    var replacementBeforeSave: Data?

    init(url: URL, resource: HistoryObjectReference) throws {
        self.url = url
        self.resource = resource
        original = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        document = try Self.decode(original)
    }

    static func payload(_ number: Int) -> HistoryPayload {
        HistoryPayload(family: family, version: 9, data: Data(String(number).utf8))
    }

    private static func decode(_ bytes: Data?) throws -> Document {
        guard let bytes else { return Document() }
        return try JSONDecoder().decode(Document.self, from: bytes)
    }

    func tokens(_ generation: UUID) throws -> Set<HistoryToken>? {
        let persisted = try Self.decode(currentBytes())
        guard persisted.receipts.allSatisfy({ $0.generation == generation }) else {
            throw ParityError("Wrong host generation")
        }
        return Set(persisted.receipts.filter(\.accepted).map(\.token))
    }

    private func currentBytes() throws -> Data? {
        FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
    }

    private func outcome(_ receipt: Receipt) -> HistoryHostOutcome {
        guard receipt.accepted else { return .rejected }
        return .accepted(receipt.members.map { member in
            HistoryEffect(memberID: member.id, undo: Self.payload(member.before), redo: Self.payload(member.after),
                          resources: [resource] + additionalResources)
        })
    }

    func deliver(_ delivery: HistoryDelivery) async -> HistoryHostOutcome {
        deliveries += 1
        do {
            if pauseInDelivery {
                let dir = url.deletingLastPathComponent()
                try Data().write(to: dir.appendingPathComponent("paused"))
                let deadline = ContinuousClock.now.advanced(by: .seconds(30))
                while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("resume").path) {
                    guard ContinuousClock.now < deadline else { throw ParityError("Timed out waiting for contender") }
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            if let replacementBeforeSave {
                try replacementBeforeSave.write(to: url, options: .atomic)
                self.replacementBeforeSave = nil
            }
            guard try currentBytes() == original else { return .unresolved }
            if let old = document.receipts.first(where: { $0.command == delivery.token.command }) {
                return old.token == delivery.token ? outcome(old) : .unresolved
            }
            var next = document
            var members: [Member] = []
            for m in delivery.members {
                guard m.payload.family.utf8.elementsEqual(Self.family.utf8), m.payload.version == 9,
                      let n = Int(String(decoding: m.payload.data, as: UTF8.self)) else { return .unresolved }
                members.append(Member(id: m.id, before: next.value, after: n))
                next.value = n
            }
            let token = delivery.token
            let receipt = Receipt(scope: token.scope, generation: token.generation, command: token.command,
                                  sequence: token.sequence, accepted: !rejectNext, members: members)
            if rejectNext { next.value = document.value }
            rejectNext = false
            next.receipts.append(receipt)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(next)
            try bytes.write(to: url, options: .atomic)
            original = bytes
            document = next
            if stopAfterDomainCommit { _exit(77) }
            if hideNextResponse { hideNextResponse = false; return .unresolved }
            return outcome(receipt)
        } catch { return .unresolved }
    }

    func outcome(for token: HistoryToken) async -> HistoryHostOutcome {
        lookups += 1
        guard fullOutcomeAvailable, let file = try? currentBytes(),
              let persisted = try? Self.decode(file),
              let known = persisted.receipts.first(where: { $0.token == token }) else { return .unresolved }
        return outcome(known)
    }
}
