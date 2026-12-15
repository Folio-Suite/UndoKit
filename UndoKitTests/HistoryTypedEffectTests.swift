// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

// A host-owned, deliberately non-Sendable effect. Encoding twice would change the saved evidence.
private final class SampleEffect {
    let bytes: Data
    var encodes = 0

    init(_ bytes: Data) { self.bytes = bytes }

    static var codec: HistoryCodec<SampleEffect> {
        HistoryCodec(identifier: "sample.bytes", encode: { value in
            value.encodes += 1
            guard value.encodes == 1 else { throw CocoaError(.coderInvalidValue) }
            return value.bytes
        }, decode: { SampleEffect($0) })
    }
}

@MainActor private final class PreparedHost: MainActorHistoryOperationHandler {
    typealias Command = Int
    typealias Effect = SampleEffect
    var saved: [HistoryToken: HistoryTypedOutcome<SampleEffect>] = [:]
    var sizes: [Int] = []
    var reorder = false
    var resources: [HistoryObjectReference] = []
    var extraUndo = 0
    var extraRedo = 0
    var failure: HistoryFailure?
    var loseReply = false
    var splice = false
    var previousContext: HistoryOperationContext?
    var deliveries = 0

    func apply(_ commands: [(UUID, Int)], context: HistoryOperationContext) async -> HistoryTypedOutcome<SampleEffect> {
        deliveries += 1
        previousContext = context
        func proposal() -> [HistoryTypedEffect<SampleEffect>] {
            commands.map { id, value in
                let undo = Data(repeating: 0, count: 100 + (value == 4 ? extraUndo : 0))
                let redo = Data(repeating: UInt8(value), count: 100 + (value == 4 ? extraRedo : 0))
                return HistoryTypedEffect(memberID: id, undo: SampleEffect(undo),
                                          redo: SampleEffect(redo), resources: resources)
            }
        }
        do {
            let effects = proposal()
            let prepared = try prepareEffects(reorder ? effects.reversed() : effects, context: context)
            sizes = [prepared.undoBytes, prepared.redoBytes]
            saved[context.token] = prepared.outcome
            if splice, case .accepted(let first) = prepared.outcome,
               case .accepted(let second) = try prepareEffects(proposal(), context: context).outcome {
                return .accepted([first[0], second[1]])
            }
            return loseReply ? .unresolved : prepared.outcome
        } catch {
            failure = error as? HistoryFailure
            return .rejected
        }
    }

    func undo(_ effects: [(UUID, SampleEffect)], context: HistoryOperationContext) async
        -> HistoryTypedOutcome<SampleEffect> {
        deliveries += 1
        guard let previousContext, let previous = saved[previousContext.token] else { return .unresolved }
        func proposal() -> [HistoryTypedEffect<SampleEffect>] {
            effects.map { id, value in
                HistoryTypedEffect(memberID: id, undo: SampleEffect(value.bytes), redo: SampleEffect(value.bytes))
            }
        }
        for invalid in [previousContext, HistoryOperationContext(token: context.token)] {
            XCTAssertThrowsError(try prepareEffects(proposal(), context: invalid)) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict)
            }
        }
        guard let prepared = try? prepareEffects(proposal(), context: context) else { return .rejected }
        saved[context.token] = prepared.outcome
        return previous
    }

    func redo(_ effects: [(UUID, SampleEffect)], context: HistoryOperationContext) async
        -> HistoryTypedOutcome<SampleEffect> { .unresolved }

    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<SampleEffect> {
        saved[token] ?? .unresolved
    }
}

@MainActor final class HistoryTypedEffectTests: XCTestCase {
    private func exercise(_ host: PreparedHost, budget: Int) async throws -> HistorySubmissionResult {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = HistorySessionConfiguration(historyURL: directory.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create, limits: HistoryLimits(maxPayloadBytes: budget))
        let operation = try HistoryOperation(operation: "sample", commandCodec: HistoryCodec<Int>.json(),
            effectCodec: SampleEffect.codec, handler: host, fingerprint: { try JSONEncoder().encode($0) })
        let owners = HistorySessions()
        let session = await owners.open(configuration: config, lease: SessionTestLease(),
                                        operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let result = await commands.submitGroup([3, 4])
        XCTAssertEqual(try session.advanced.historyPage(limit: 2).count, host.saved.count)
        XCTAssertEqual(session.status.phase, .ready)
        await session.close()
        return result
    }

    func testEachDirectionFitsExactlyOrRefusesBeforeCommitIncludingEnvelopes() async throws {
        let probe = PreparedHost()
        assertAccepted(try await exercise(probe, budget: 4096))
        let limit = try XCTUnwrap(probe.sizes.first)
        XCTAssertGreaterThan(limit, 201)
        let exact = PreparedHost()
        assertAccepted(try await exercise(exact, budget: limit))
        XCTAssertEqual(exact.sizes, [limit, limit])
        for (undo, redo) in [(1, 0), (0, 1)] {
            let measurement = PreparedHost()
            measurement.extraUndo = undo
            measurement.extraRedo = redo
            assertAccepted(try await exercise(measurement, budget: 4096))
            XCTAssertEqual(measurement.sizes, [limit + undo, limit + redo])
            let host = PreparedHost()
            host.extraUndo = undo
            host.extraRedo = redo
            let result = try await exercise(host, budget: limit)
            XCTAssertEqual(result, .rejected)
            XCTAssertTrue(host.saved.isEmpty)
            XCTAssertEqual(host.failure?.cause, .capacity)
        }
    }

    func testOrderAndResourceRulesRunBeforeTheHostSaves() async throws {
        let reversed = PreparedHost()
        reversed.reorder = true
        let reference = HistoryObjectReference(storeID: UUID(), objectKey: String(repeating: "x", count: 300))
        let duplicate = PreparedHost()
        duplicate.resources = [reference, reference]
        let tooLarge = PreparedHost()
        tooLarge.resources = [reference]
        for host in [reversed, duplicate, tooLarge] {
            let result = try await exercise(host, budget: 600)
            XCTAssertEqual(result, .rejected)
            XCTAssertEqual(host.failure?.cause, host === tooLarge ? .capacity : .invalidInput)
            XCTAssertTrue(host.saved.isEmpty)
        }
    }

    func testInvalidRepliesSuspendUntilTheCorrectReceiptIsRead() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = PreparedHost()
        let operation = try HistoryOperation(operation: "sample", commandCodec: HistoryCodec<Int>.json(),
            effectCodec: SampleEffect.codec, handler: host, fingerprint: { try JSONEncoder().encode($0) })
        let owners = HistorySessions()
        let session = await owners.open(configuration: applicationConfig(directory), lease: SessionTestLease(),
                                        operations: [operation.erased])
        let commands = try session.commands(for: operation)
        assertAccepted(await commands.submit(3))
        // Undo reuses the original member ID. Only the new callback can authorize preparation.
        guard case .unresolved = await session.undo() else {
            XCTFail("Accepted a stale token")
            return
        }
        XCTAssertEqual(session.status.phase, .suspended)
        XCTAssertEqual(try session.advanced.historyPage(limit: 3).count, 1)
        guard case .accepted? = await session.reconcile() else {
            XCTFail("Lost the Undo receipt")
            return
        }
        XCTAssertEqual(session.status.phase, .ready)
        XCTAssertEqual(host.deliveries, 2)

        host.splice = true
        guard case .unresolved = await commands.submitGroup([3, 4]) else {
            XCTFail("Mixed two proposals")
            return
        }
        XCTAssertEqual(session.status.phase, .suspended)
        XCTAssertEqual(try session.advanced.historyPage(limit: 3).count, 2)
        guard case .accepted? = await session.reconcile() else {
            XCTFail("Lost the group receipt")
            return
        }
        XCTAssertEqual(session.status.phase, .ready)
        XCTAssertEqual(try session.advanced.historyPage(limit: 3).count, 3)
        XCTAssertEqual(host.deliveries, 3)
        await session.close()
    }

    func testCommittedProposalSurvivesLostReplyAndCompatibleReregistration() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let config = applicationConfig(directory)
        let host = PreparedHost()
        func declare(_ version: Int) throws -> HistoryOperation<Int> {
            try HistoryOperation(operation: "sample", effectVersion: version, commandCodec: .json(),
                effectCodec: SampleEffect.codec, handler: host, fingerprint: { try JSONEncoder().encode($0) })
        }
        host.loseReply = true
        let first = try declare(1)
        let session = await owners.open(configuration: config, lease: SessionTestLease(), operations: [first.erased])
        let commands = try session.commands(for: first)
        guard case .unresolved = await commands.submitGroup([3, 4]) else {
            XCTFail("Expected lost reply")
            return
        }
        let token = try XCTUnwrap(host.saved.keys.first)
        await session.close()

        let reopen = applicationConfig(directory, scope: config.scope, working: config.workingIdentity, mode: .existing)
        for version in [2, 1] {
            let registration = try declare(version)
            let recovered = await owners.open(configuration: reopen, lease: SessionTestLease(),
                                              operations: [registration.erased])
            if version == 2 {
                XCTAssertEqual(recovered.status.phase, .suspended)
                XCTAssertTrue(try recovered.advanced.historyPage(limit: 1).isEmpty)
            } else {
                XCTAssertEqual(recovered.status.phase, .ready)
                XCTAssertEqual(try recovered.advanced.readIdentity().latestGroupID, token.command)
            }
            XCTAssertEqual(host.deliveries, 1)
            await recovered.close()
        }
    }

    func testPreparedGroupUsesTheExactEnvelopesOnce() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = PreparedHost()
        let operation = try HistoryOperation(operation: "sample", commandCodec: HistoryCodec<Int>.json(),
            effectCodec: SampleEffect.codec, handler: host, fingerprint: { try JSONEncoder().encode($0) })
        let owners = HistorySessions()
        let session = await owners.open(configuration: applicationConfig(directory), lease: SessionTestLease(),
                                        operations: [operation.erased])
        let commands = try session.commands(for: operation)
        let baseline = try session.advanced.createCheckpoint(id: UUID(), name: "Initial", state: payload(0))
        assertAccepted(await commands.submitGroup([3, 4]))
        XCTAssertEqual(host.saved.count, 1)
        let reader = session.advanced
        let id = try XCTUnwrap(reader.readIdentity().latestGroupID)
        let plan = try reader.beginRecoveryPlan(from: .checkpoint(baseline.id), to: .group(id), using: .acceptedEffects)
        let actual = try (0..<2).map {
            try reader.recoveryMaterial(plan, groupID: id, ordinal: $0).payload.data.count
        }.reduce(0, +)
        let decoded = try host.recoveryEffect(plan, groupID: id, ordinal: 1, from: reader)
        XCTAssertEqual(decoded.effect.bytes, Data(repeating: 4, count: 100))
        XCTAssertEqual(decoded.ordinal, 1)
        XCTAssertThrowsError(try PreparedHost().recoveryEffect(plan, groupID: id, ordinal: 1, from: reader)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict)
        }
        reader.releaseRecoveryPlan(plan)
        XCTAssertThrowsError(try host.recoveryEffect(plan, groupID: id, ordinal: 1, from: reader)) {
            XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
        }
        XCTAssertGreaterThan(actual, 200)
        XCTAssertEqual(host.sizes, [actual, actual])
        await session.close()
    }
}

extension HistoryTypedEffectTests {
    func testIncompatibleHistoricalReaderCannotBypassTheRegisteredFormat() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let owners = HistorySessions()
        let config = applicationConfig(directory)
        let host = PreparedHost()
        func registration(_ name: String) throws -> HistoryOperation<Int> {
            try HistoryOperation(operation: name, commandCodec: .json(), effectCodec: SampleEffect.codec,
                                 handler: host, fingerprint: { try JSONEncoder().encode($0) })
        }
        let old = try registration("old")
        let current = try registration("current")
        let initial = await owners.open(configuration: config, lease: SessionTestLease(),
                                        operations: [old.erased, current.erased])
        let checkpoint = try initial.advanced.createCheckpoint(id: UUID(), name: nil, state: payload(0))
        let commands = try initial.commands(for: old)
        guard case .accepted(let receipt) = await commands.submit(3) else {
            XCTFail("Initial edit failed")
            return
        }
        let currentCommands = try initial.commands(for: current)
        assertAccepted(await currentCommands.submit(4))
        await initial.close()

        // Only the newest family is needed for immediate Undo. The older effect still
        // requires its own compatible registration before it can be read.
        let existing = applicationConfig(directory, scope: config.scope,
                                         working: config.workingIdentity, mode: .existing)
        for alternative in try incompatibleReaders(host) {
            let reopened = await owners.open(configuration: existing, lease: SessionTestLease(),
                                             operations: [alternative, current.erased])
            let reader = reopened.advanced
            let before = try reader.readIdentity()
            let plan = try reader.beginRecoveryPlan(from: .checkpoint(checkpoint.id), to: .group(receipt.groupID),
                                                    using: .acceptedEffects)
            XCTAssertThrowsError(try host.recoveryEffect(plan, groupID: receipt.groupID, ordinal: 0, from: reader)) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .compatibility)
            }
            XCTAssertNoThrow(try reader.recoveryMaterial(plan, groupID: receipt.groupID, ordinal: 0))
            XCTAssertEqual(try reader.readIdentity(), before)
            XCTAssertEqual(host.deliveries, 2)
            reader.releaseRecoveryPlan(plan)
            await reopened.close()
        }
    }

    private func incompatibleReaders(_ host: PreparedHost) throws -> [AnyHistoryOperation] {
        func declaration(_ family: String = "old", version: Int = 1, id: String = "sample.bytes",
                         settings: Data = Data(), unreadable: Bool = false) throws -> AnyHistoryOperation {
            let codec = HistoryCodec<SampleEffect>(identifier: id, configuration: settings, encode: { $0.bytes },
                decode: { bytes in
                    if unreadable { throw CocoaError(.coderReadCorrupt) }
                    return SampleEffect(bytes)
                })
            return try HistoryOperation<Int>(operation: family, effectVersion: version, commandCodec: .json(),
                effectCodec: codec, handler: host, fingerprint: { try JSONEncoder().encode($0) }).erased
        }
        return try [declaration("absent"), declaration(version: 2), declaration(id: "other"),
                    declaration(settings: Data([9])), declaration(unreadable: true),
        ]
    }
}
