// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import AppKit
@testable import UndoKit

func result(_ submission: HistorySubmissionResult) -> String {
    switch submission {
    case .accepted: "accepted"
    case .noChange: "noChange"
    case .rejected: "rejected"
    case .unexecuted(let why): "unexecuted/\(why.cause)"
    case .failed(let why): "failed/\(why.cause)"
    case .unresolved(let why): "unresolved/\(why.cause)"
    @unknown default: "unknown"
    }
}

@MainActor final class Desk {
    let paper: Paper
    let collection = HistorySessions()
    let session: HistorySession
    let commands: HistoryCommands<Intent>
    let first, second: HistoryAttachment
    let a, b: Window
    let ownerA = NSObject(), ownerB = NSObject()
    let journal: URL
    var evidence: Data? { try? Data(contentsOf: journal) }
    init(_ root: URL, existing: Bool = false, initial: Ink = .start, cap: Int = 4096) async throws {
        let paper = Paper(root)
        self.paper = paper
        paper.record.initial.paragraph = initial
        let (session, commands) = try await paper.connect(collection, mode: existing ? .existing : .create)
        self.session = session
        self.commands = commands
        let codec = HistoryCodec<String>(identifier: "rain.canonical.v1", configuration: Data(String(cap).utf8),
            encode: { value in
                guard let bytes = Data(base64Encoded: value), bytes.count <= cap else {
                    throw HistoryFailure(.capacity, stage: .preparation, disposition: .suspended)
                }
                return bytes
            }, decode: { bytes in
                guard bytes.count <= cap else { throw CocoaError(.fileReadTooLarge) }
                _ = try JSONDecoder().decode(Ink.self, from: bytes)
                return bytes.base64EncodedString()
            })
        let field = HistoryField<String>(
            id: "p7", mappingID: "paragraph.v1", codec: codec, commands: commands,
            read: { HistoryFieldSnapshot(value: paper.page.paragraph.wire, revision: paper.revision) },
            makeCommands: { base, proposal in
                guard base.value != proposal else { return [] }
                return [.replace("p7", base.revision, try Ink.decode(proposal))]
            })
        journal = root.appendingPathComponent("HistoryDrafts")
            .appendingPathComponent(paper.record.working.uuidString)
            .appendingPathComponent(paper.record.scope.uuidString).appendingPathComponent("7037.json")
        first = try session.attach(owner: ownerA)
        second = try session.attach(owner: ownerB)
        a = try await Window(first, field: field)
        b = try await Window(second, field: field)
    }
    func show(_ label: String) {
        let state = session.status
        let reason = state.issue.map { "/\($0.cause)" } ?? ""
        let draft = session.nativeCoordinator.fields["p7"]
        let prepared = draft?.prepared?.id.uuidString ?? "-"
        let count = (try? session.advanced.historyPage(limit: 20).count) ?? -1
        print(label, "| A", a.view.ink, a.stack, "marked", a.view.hasMarkedText(), "| B", b.view.ink,
              "| host", paper.page.paragraph, "flag", paper.page.flag, "effects", paper.count, "groups", count,
              "|", "\(state.phase)"+reason, "live", first.hasLiveTransaction, "decision", state.requiresDraftDecision,
              "journal", evidence?.count ?? 0, "prepared", prepared, "calls", paper.calls)
    }
    func saveB() throws {
        let file = FileManager.default
        let stage = paper.root.appendingPathComponent(UUID().uuidString)
        try file.createDirectory(at: stage, withIntermediateDirectories: false)
        let destination = stage.appendingPathComponent("History.sqlite")
        var copied = false
        do {
            try second.session.advanced.withSynchronousCoordinatedCopy(to: destination) { _ in
                try file.copyItem(at: self.paper.file, to: stage.appendingPathComponent("Paper.json"))
                copied = true
            }
            try file.moveItem(at: stage, to: paper.root.appendingPathComponent("saved"))
            print("B Save published at", paper.count)
        } catch {
            let why = (error as? HistoryFailure).map { String(describing: $0.cause) } ?? "other"
            print("B Save refused", why, "host copied", copied, "history copied", file.fileExists(atPath: destination.path))
            try file.removeItem(at: stage)
        }
    }
    func requestsB() async throws {
        try saveB()
        show("B Undo " + result(await second.undo()))
        show("B flag " + result(await commands.submit(.toggleFlag)))
    }
    func close() async {
        await collection.closeAll()
        print("close", session.status.phase)
    }
}
