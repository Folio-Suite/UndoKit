// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Compiled against both the published 0.2.0 library and today's reader.
@MainActor enum Migration020Fixture {
    static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "BEEF0200-0000-4000-8000-%012X", number))!
    }
    static let working = id(1)
    static let mainScope = id(2)
    static let otherScope = id(3)
    static let resource = HistoryObjectReference(storeID: id(4), objectKey: "shared", versionKey: "original")
    static let limits = HistoryLimits(maxUndoGroups: 2)

    static func command(_ number: Int, _ values: [Int], generation: UUID? = nil) -> HistoryCommand {
        HistoryCommand(
            id: id(number), fingerprint: Data(values.map(String.init).joined(separator: ",").utf8),
            members: values.enumerated().map {
                HistoryMember(
                    id: id(number * 10 + 1000 + $0.offset), payload: PersistenceEvidenceHost.payload($0.element))
            }, presentation: HistoryPayload(family: "title", version: 3, data: Data("Group \(number)".utf8)),
            expectedGeneration: generation)
    }

    static func host(in root: URL, foreign: Bool = false) throws -> PersistenceEvidenceHost {
        let folder = foreign ? root.appendingPathComponent("foreign") : root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try PersistenceEvidenceHost(directory: folder, resource: resource)
    }

    static func accepted(_ result: HistoryResult) throws -> HistoryReceipt {
        guard case .accepted(let receipt) = result else { throw FixtureError("Expected acceptance: \(result)") }
        return receipt
    }

    struct FixtureError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    struct Position: Codable, Equatable {
        let generation: UUID
        let committedVersion: Int64
        let latestSequence: Int64
        let latestGroup: UUID?
        let canUndo: Bool
        let canRedo: Bool
        let groups: [Group]
        let holds: [UUID]
        let checkpoints: [UUID]
    }

    struct Group: Codable, Equatable {
        let id: UUID
        let kind: String
        let sequence: Int64
        let source: UUID?
        let compensation: UUID?
        let origin: UUID?
        let members: Int
        let recordedAt: Date
    }

    struct Snapshot: Codable, Equatable {
        let storeIdentity: UUID
        let main: Position
        let foreign: Position
        let resourceCount: Int
    }

    static func position(_ engine: HistoryEngine) throws -> Position {
        let identity = try engine.readIdentity()
        return try Position(
            generation: identity.generation, committedVersion: identity.committedVersion,
            latestSequence: identity.latestAcceptedSequence, latestGroup: identity.latestGroupID,
            canUndo: engine.snapshot.canUndo, canRedo: engine.snapshot.canRedo,
            groups: engine.historyPage(limit: 100).map {
                Group(
                    id: $0.groupID, kind: $0.kind.rawValue, sequence: $0.sequence, source: $0.sourceGroupID,
                    compensation: $0.compensationGroupID, origin: $0.restorationOrigin,
                    members: $0.memberCount, recordedAt: $0.recordedAt)
            }, holds: engine.retentionHolds().map(\.id).sorted { $0.uuidString < $1.uuidString },
            checkpoints: engine.checkpoints(limit: 100).map(\.id))
    }

    static func snapshot(_ store: HistoryStore, _ main: HistoryEngine, _ foreign: HistoryEngine) throws -> Snapshot {
        try Snapshot(
            storeIdentity: store.storeIdentity, main: position(main), foreign: position(foreign),
            resourceCount: store.requiredObjects(in: resource.storeID, limit: 100).objects.first?.referenceCount
                ?? 0)
    }
}
