// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit
import XCTest

// A single-field package writer. This file can also run against the public framework alone.
@MainActor private final class PackageWriter: HistoryHostLease, MainActorHistoryOperationHandler {
    typealias Command = Int
    typealias Effect = Int

    struct Edit: Codable {
        let scope: UUID
        let generation: UUID
        let sequence: Int64
        let command: UUID
        let member: UUID
        let before: Int
        let after: Int

        var token: HistoryToken {
            HistoryToken(scope: scope, generation: generation, sequence: sequence, command: command)
        }
        var outcome: HistoryTypedOutcome<Int> {
            .accepted([HistoryTypedEffect(memberID: member, undo: before, redo: after)])
        }
    }

    let folder: URL
    private(set) var edits: [Edit] = []
    var value: Int { edits.last?.after ?? 0 }
    var dataURL: URL { folder.appendingPathComponent("Document.json") }
    var assetURL: URL { folder.appendingPathComponent("Asset") }

    init(_ folder: URL) { self.folder = folder }

    func open(_ mode: HistoryOpenMode) async throws {
        if mode == .create {
            try Data(repeating: 42, count: 1_048_576).write(to: assetURL, options: .withoutOverwriting)
        } else {
            edits = try JSONDecoder().decode([Edit].self, from: Data(contentsOf: dataURL))
        }
    }
    func close() async throws {}

    func apply(_ commands: [(UUID, Int)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Int> {
        let token = context.token
        if let saved = edits.first(where: { $0.token == token }) { return saved.outcome }
        guard commands.count == 1, let (id, next) = commands.first else { return .rejected }
        let entry = Edit(scope: token.scope, generation: token.generation, sequence: token.sequence,
                         command: token.command, member: id, before: value, after: next)
        do {
            try JSONEncoder().encode(edits + [entry]).write(to: dataURL, options: .atomic)
            edits.append(entry)
            return entry.outcome
        } catch { return .unresolved }
    }
    func undo(_ effects: [(UUID, Int)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Int> {
        await apply(effects, context: context)
    }
    func redo(_ effects: [(UUID, Int)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Int> {
        await apply(effects, context: context)
    }
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Int> {
        edits.first { $0.token == token }?.outcome ?? .unresolved
    }

    func connect(_ owners: HistorySessions, _ config: HistorySessionConfiguration) async throws
        -> (HistorySession, HistoryCommands<Int>) {
        let operation = try HistoryOperation(operation: "number", commandCodec: .json(), effectCodec: .json(),
            handler: self, fingerprint: { try JSONEncoder().encode($0) })
        let session = await owners.open(documentURL: folder, mode: config.mode, lease: self) {
            let accepted = Set(self.edits.map(\.token))
            return HistorySessionSetup(configuration: config, operations: [operation.erased],
                                       acceptedTokens: { generation in
                guard accepted.allSatisfy({ $0.generation == generation }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return accepted
            })
        }
        XCTAssertEqual(session.status.phase, .ready)
        return (session, try session.commands(for: operation))
    }

    func write(_ session: HistorySession, to history: URL) throws {
        try session.advanced.withSynchronousCoordinatedCopy(to: history) { destination in
            let package = destination.deletingLastPathComponent()
            for file in [self.dataURL, self.assetURL] {
                try FileManager.default.copyItem(at: file, to: package.appendingPathComponent(file.lastPathComponent))
            }
        }
    }
}

@MainActor final class HistorySynchronousCopyTests: XCTestCase {
    func testDocumentWriterCapturesMatchingReceiptAndIndependentUndoRedo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let staging = root.appendingPathComponent("Staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let owners = HistorySessions()
        let original = PackageWriter(root)
        let config = HistorySessionConfiguration(historyURL: root.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create)
        let (source, commands) = try await original.connect(owners, config)
        guard case .accepted(let receipt) = await commands.submit(42) else {
            XCTFail("Edit failed")
            return
        }
        let settled = await source.settleEditing()
        XCTAssertEqual(settled, .noChange)
        let history = staging.appendingPathComponent("History.sqlite")
        try original.write(source, to: history)
        guard case .accepted = await commands.submit(99) else {
            XCTFail("Original remained fenced")
            return
        }
        let copy = PackageWriter(staging)
        let independent = HistorySessionConfiguration(historyURL: history, scope: config.scope, workingIdentity: UUID(),
            mode: .independentCopy(sourceWorkingIdentity: config.workingIdentity))
        let (reopened, _) = try await copy.connect(owners, independent)
        XCTAssertEqual(copy.edits.map(\.token), [receipt.token])
        XCTAssertEqual(copy.value, 42)
        XCTAssertEqual(try Data(contentsOf: copy.assetURL), try Data(contentsOf: original.assetURL))
        XCTAssertEqual(try reopened.advanced.readIdentity().latestGroupID, receipt.groupID)
        guard case .accepted = await reopened.undo() else {
            XCTFail("Independent Undo failed")
            return
        }
        XCTAssertEqual(copy.value, 0)
        guard case .accepted = await reopened.redo() else {
            XCTFail("Independent Redo failed")
            return
        }
        XCTAssertEqual(copy.value, 42)
        XCTAssertEqual(original.value, 99)
        await owners.closeAll()
    }
}

extension HistorySynchronousCopyTests {
    func testFailedWriterCannotPublishOrMutateAndCanRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let staging = root.appendingPathComponent("Partial")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let owners = HistorySessions()
        let writer = PackageWriter(root)
        let config = HistorySessionConfiguration(historyURL: root.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create)
        let (session, commands) = try await writer.connect(owners, config)
        guard case .accepted = await commands.submit(7) else {
            XCTFail("Initial edit failed")
            return
        }
        let source = try Data(contentsOf: writer.dataURL)
        let advanced = session.advanced
        let before = try advanced.readIdentity()
        let destination = staging.appendingPathComponent("History.sqlite")
        let partial = staging.appendingPathComponent("Unfinished")
        let occupied = Data("other owner's data".utf8)
        try occupied.write(to: destination)
        for taken in [config.historyURL, destination] {
            XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: taken) { _ in
                XCTFail("Called the writer for an occupied path")
            }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .identityConflict) }
        }
        XCTAssertEqual(try Data(contentsOf: destination), occupied)
        try FileManager.default.removeItem(at: destination)

        XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
            XCTAssertThrowsError(try advanced.setRecording(.off)) {
                XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy)
            }
            XCTAssertThrowsError(try advanced.withSynchronousCoordinatedCopy(to: partial) { _ in
                XCTFail("Admitted nested maintenance")
            }) { XCTAssertEqual(($0 as? HistoryFailure)?.cause, .busy) }
            try source.write(to: partial)
            throw CocoaError(.fileWriteOutOfSpace)
        }) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: partial), source)
        XCTAssertEqual(try Data(contentsOf: writer.dataURL), source)
        XCTAssertEqual(try advanced.readIdentity(), before)
        XCTAssertEqual(try advanced.recordingMode(), .on)
        try FileManager.default.removeItem(at: partial)
        try writer.write(session, to: destination)
        guard case .accepted = await session.undo() else {
            XCTFail("The original could no longer undo")
            return
        }
        XCTAssertEqual(writer.value, 0)
        await owners.closeAll()
    }
}

extension HistorySynchronousCopyTests {
    // Report time and logical staging bytes without a machine-dependent performance assertion.
    func testRepeatedPackageWritesIncludeHistoryReceiptsAndAsset() async throws {
        let scaled = ProcessInfo.processInfo.environment["UNDOKIT_SCALE_SMOKE"] == "1"
        let count = scaled ? 100 : 3
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let owners = HistorySessions()
        let writer = PackageWriter(root)
        let config = HistorySessionConfiguration(historyURL: root.appendingPathComponent("History.sqlite"),
            scope: UUID(), workingIdentity: UUID(), mode: .create)
        let (session, commands) = try await writer.connect(owners, config)
        for value in 1...count {
            guard case .accepted = await commands.submit(value) else {
                XCTFail("Source edit failed")
                return
            }
        }
        let settled = await session.settleEditing()
        XCTAssertEqual(settled, .noChange)
        let document = try Data(contentsOf: writer.dataURL)
        for sample in 1...(scaled ? 11 : 2) {
            let folder = root.appendingPathComponent("Sample-\(sample)")
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            let history = folder.appendingPathComponent("History.sqlite")
            let start = ContinuousClock.now
            try writer.write(session, to: history)
            let duration = start.duration(to: .now)
            let files = try manager.contentsOfDirectory(atPath: folder.path)
            XCTAssertEqual(Set(files), ["Document.json", "Asset", "History.sqlite"])
            let databaseBytes = try XCTUnwrap(history.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let staged = try Data(contentsOf: folder.appendingPathComponent("Document.json"))
            XCTAssertEqual(staged, document)
            let asset = folder.appendingPathComponent("Asset")
            let assetBytes = try XCTUnwrap(asset.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            XCTAssertEqual(assetBytes, 1_048_576)
            if scaled {
                print("Package capture \(sample) \(duration) history=\(databaseBytes) " +
                      "document=\(staged.count) asset=\(assetBytes)")
            }
            try manager.removeItem(at: folder)
        }
        await owners.closeAll()
    }
}
