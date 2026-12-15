// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension RetainedHistory {
    func branchPage(_ query: HistoryBranchQuery, after cursor: HistoryBranchCursor?,
                    limit: Int) throws -> HistoryBranchPage {
        guard limit > 0, limit <= limits.maxReadPage else {
            throw HistoryFailure(.capacity, stage: .admission, disposition: .usable)
        }
        let identity = try readIdentity()
        let tree = try HistoryBranchReader(history: history)
        let position = try HistoryBranchPosition(
            identity: identity, current: tree.current(identity),
            nextUndo: snapshot.canUndo ? activity.inverseIDs.undo : nil,
            nextRedo: snapshot.canRedo ? activity.inverseIDs.redo : nil)
        if let cursor, cursor.reader != branchReaderID || cursor.query != query || cursor.position != position {
            throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        }
        var ancestryStart: HistoryBranchLink?
        var nodes: [HistoryBranchNode] = []
        var checkpoints: [HistoryBranchCheckpoint] = []
        var gaps: [ClosedRange<Int64>] = []
        let continuation: Int64?
        switch query {
        case .ancestry(let start):
            let link = try start.map { try tree.location(after: tree.group($0)) } ?? position.current
            ancestryStart = link
            (nodes, continuation) = try tree.ancestry(from: link, cursor: cursor, limit: limit)
        case .children(let parent):
            (nodes, continuation) = try tree.children(of: parent, after: cursor?.sequence, limit: limit)
        case .tips:
            (nodes, continuation) = try tree.tips(after: cursor?.sequence, limit: limit)
        case .checkpoints:
            (checkpoints, continuation) = try tree.checkpoints(after: cursor?.sequence, limit: limit)
        case .gaps:
            (gaps, continuation) = try tree.gaps(after: cursor?.sequence, limit: limit)
        }
        let next = continuation.map {
            HistoryBranchCursor(reader: branchReaderID, position: position, query: query, sequence: $0)
        }
        return HistoryBranchPage(position: position, ancestryStart: ancestryStart, nodes: nodes,
                                 checkpoints: checkpoints, gaps: gaps, nextCursor: next)
    }
}

/// Follow explicit structural links. Sequence numbers order acceptances but do not identify parents.
@MainActor private struct HistoryBranchReader {
    let history: HistoryScopeStorage
    let scopeRow: HistoryScopeRecord
    let latestGap: Int64

    init(history: HistoryScopeStorage) throws {
        self.history = history
        scopeRow = try history.scopeRecord()
        latestGap = try history.records.gaps(after: 0, ascending: false, limit: 1).first?.upperInclusiveSequence ?? 0
    }

    func current(_ identity: HistoryReadIdentity) throws -> HistoryBranchLink {
        guard let id = identity.latestGroupID else {
            return latestGap > scopeRow.latestAcceptedSequence ? .recordingBoundary : .root
        }
        return try location(after: group(id))
    }

    func ancestry(from link: HistoryBranchLink, cursor: HistoryBranchCursor?,
                  limit: Int) throws -> ([HistoryBranchNode], Int64?) {
        var row: HistoryOperationRecord?
        if let cursor {
            row = try history.records.acceptedGroup(at: cursor.sequence)
        } else {
            row = try command(at: link)
        }
        var nodes: [HistoryBranchNode] = []
        while let group = row, nodes.count < limit {
            let item = try node(group)
            nodes.append(item)
            row = try command(at: item.parent)
        }
        return (nodes, row?.sequence)
    }

    func children(of id: UUID?, after sequence: Int64?, limit: Int) throws -> ([HistoryBranchNode], Int64?) {
        if let id, try group(id).kind != HistoryEntryKind.command.rawValue {
            throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        }
        let rows = try history.records.children(parent: id, after: sequence ?? 0, limit: limit + 1)
        let page = rows.prefix(limit)
        return (try page.map(node), rows.count > limit ? page.last?.sequence : nil)
    }

    func tips(after sequence: Int64?, limit: Int) throws -> ([HistoryBranchNode], Int64?) {
        let rows = try history.records.newestCommands(before: sequence ?? Int64.max, limit: limit + 1)
        let page = rows.prefix(limit)
        let parents = try history.records.parentKeys(in: page.compactMap { $0.commandID })
        let leaves = try page.filter { !parents.contains($0.commandID ?? "") }.map(node)
        return (leaves, rows.count > limit ? page.last?.sequence : nil)
    }

    private func node(_ row: HistoryOperationRecord) throws -> HistoryBranchNode {
        let recovery: HistoryBranchRecovery
        if !scopeRow.recordingEnabled || row.sequence < scopeRow.currentBaselineSequence {
            recovery = .recordingBoundary
        } else {
            recovery = row.sequence < latestGap ? .gap : .fromCurrent
        }
        return try HistoryBranchNode(entry: HistoryEntry(row), parent: parent(of: row), recovery: recovery)
    }

    func group(_ id: UUID) throws -> HistoryOperationRecord {
        guard let row = try history.records.groupRecord(key: id.uuidString) else {
            throw HistoryFailure(.missingHistory, stage: .admission, disposition: .usable)
        }
        return row
    }

    private func command(at link: HistoryBranchLink) throws -> HistoryOperationRecord? {
        guard case .group(let id) = link else { return nil }
        return try group(id)
    }

    func location(after row: HistoryOperationRecord) throws -> HistoryBranchLink {
        switch try history.branchStep(after: row) {
        case .group(let original): return .group(try original.uuid(original.commandID))
        case .parent(let original): return try parent(of: original)
        case .none: return .unavailable
        }
    }

    // Both rows name their last recorded acceptance. Only unrecorded work can leave
    // a gap strictly between that predecessor and the row itself.
    private func recordingBreak(after previous: Int64, before sequence: Int64) throws -> Bool {
        guard sequence > previous, previous >= 0 else { throw invalidMetadata }
        guard latestGap > previous else { return false }
        return try history.records.hasGap(lowerExclusive: previous, upperInclusive: sequence - 1)
    }

    private func parent(of row: HistoryOperationRecord) throws -> HistoryBranchLink {
        if let key = row.previousUndoKey {
            guard let parent = try history.records.groupRecord(key: key),
                  parent.kind == HistoryEntryKind.command.rawValue, parent.sequence < row.sequence else {
                return .unavailable
            }
            return .group(try parent.uuid(key))
        }
        if try recordingBreak(after: row.previousAcceptedSequence, before: row.sequence) {
            return .recordingBoundary
        }
        if row.previousAcceptedSequence == 0 { return .root }
        guard let previous = try history.records.acceptedGroup(at: row.previousAcceptedSequence),
              case .parent(let sibling) = try history.branchStep(after: previous),
              sibling.previousUndoKey == nil else { return .unavailable }
        if try recordingBreak(after: sibling.previousAcceptedSequence, before: sibling.sequence) {
            return .recordingBoundary
        }
        if sibling.previousAcceptedSequence == 0 { return .root }
        return try startBeforeSibling(sibling)
    }

    // A long series of first edits and their Undos has no parent keys. Prove zero
    // depth with two store counts instead of replaying the series. Only a complete
    // interval from a known baseline permits this proof. It cannot identify a group.
    private func startBeforeSibling(_ sibling: HistoryOperationRecord) throws -> HistoryBranchLink {
        let baseline = scopeRow.currentBaselineSequence < sibling.sequence ? scopeRow.currentBaselineSequence : 0
        let records = history.records
        guard try !records.hasGap(lowerExclusive: baseline, upperInclusive: sibling.sequence) else {
            return .unavailable
        }
        let forward = try records.acceptedCount(after: baseline, before: sibling.sequence,
            kinds: [HistoryEntryKind.command.rawValue, HistoryEntryKind.redo.rawValue])
        let reverse = try records.acceptedCount(after: baseline, before: sibling.sequence,
            kinds: [HistoryEntryKind.undo.rawValue])
        guard forward == reverse else { return .unavailable }
        return try records.hasGap(lowerExclusive: 0, upperInclusive: baseline) ? .recordingBoundary : .root
    }
}

private extension HistoryBranchReader {
    func checkpoints(after sequence: Int64?, limit: Int) throws -> ([HistoryBranchCheckpoint], Int64?) {
        let rows = try history.records.checkpointMetadata(after: sequence ?? 0, limit: limit + 1)
        let checkpoints = try rows.prefix(limit).map { row in
            guard let raw = row["key"] as? String, let id = UUID(uuidString: raw),
                  let sequence = row["sequence"] as? Int64,
                  let previous = row["latestAcceptedSequence"] as? Int64,
                  previous >= 0, previous < sequence else { throw invalidMetadata }
            let info = HistoryCheckpointInfo(id: id, name: row["name"] as? String, sequence: sequence,
                                             recordedAt: row["recordedAt"] as? Date ?? .distantPast)
            let position: HistoryBranchLink
            if try recordingBreak(after: previous, before: sequence) {
                position = .recordingBoundary
            } else if previous == 0 {
                position = .root
            } else if let group = try history.records.acceptedGroup(at: previous) {
                position = try location(after: group)
            } else {
                position = .unavailable
            }
            return HistoryBranchCheckpoint(info: info, position: position)
        }
        return (checkpoints, rows.count > limit ? checkpoints.last?.info.sequence : nil)
    }

    func gaps(after sequence: Int64?, limit: Int) throws -> ([ClosedRange<Int64>], Int64?) {
        let rows = try history.records.gaps(after: sequence ?? 0, ascending: true, limit: limit + 1)
        let ranges = try rows.prefix(limit).map { row in
            guard row.lowerExclusiveSequence >= 0, row.lowerExclusiveSequence < row.upperInclusiveSequence
            else { throw invalidMetadata }
            return (row.lowerExclusiveSequence + 1)...row.upperInclusiveSequence
        }
        return (ranges, rows.count > limit ? ranges.last?.upperBound : nil)
    }

    var invalidMetadata: HistoryFailure {
        HistoryFailure(.corruptHistory, stage: .reconciliation, disposition: .usable)
    }
}
