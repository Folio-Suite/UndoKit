// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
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
        var nodes: [HistoryBranchNode] = []
        var checkpoints: [HistoryBranchCheckpoint] = []
        var gaps: [ClosedRange<Int64>] = []
        let continuation: Int64?
        switch query {
        case .ancestry(let start):
            (nodes, continuation) = try tree.ancestry(
                start: start, current: position.current, cursor: cursor, limit: limit)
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
        return HistoryBranchPage(position: position, nodes: nodes, checkpoints: checkpoints,
                                 gaps: gaps, nextCursor: next)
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
        let request = HistoryGapRecord.fetchRequest()
        let key = #keyPath(HistoryGapRecord.upperInclusiveSequence)
        request.predicate = NSPredicate(format: "%K == %@", #keyPath(HistoryGapRecord.scopeKey),
                                        history.scope.uuidString)
        request.sortDescriptors = [NSSortDescriptor(key: key, ascending: false)]
        request.fetchLimit = 1
        latestGap = try history.context.fetch(request).first?.upperInclusiveSequence ?? 0
    }

    func current(_ identity: HistoryReadIdentity) throws -> HistoryBranchLink {
        guard let id = identity.latestGroupID else {
            return latestGap > scopeRow.latestAcceptedSequence ? .recordingBoundary : .root
        }
        return try location(after: group(id))
    }

    func ancestry(start: UUID?, current: HistoryBranchLink, cursor: HistoryBranchCursor?,
                  limit: Int) throws -> ([HistoryBranchNode], Int64?) {
        var row: HistoryOperationRecord?
        if let cursor {
            row = try history.acceptedGroup(at: cursor.sequence)
        } else {
            let link = try start.map { try location(after: group($0)) } ?? current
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
        let key = #keyPath(HistoryOperationRecord.previousUndoKey)
        let filter: NSPredicate
        if let id {
            guard try group(id).kind == "command" else {
                throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
            }
            filter = NSPredicate(format: "%K == %@", key, id.uuidString)
        } else {
            filter = NSPredicate(format: "%K == nil", key)
        }
        let (rows, next) = try commands(after: sequence, matching: filter, limit: limit)
        return (try rows.map(node), next)
    }

    func tips(after sequence: Int64?, limit: Int) throws -> ([HistoryBranchNode], Int64?) {
        let (rows, next) = try commands(after: sequence, matching: nil, limit: limit, ascending: false)
        guard !rows.isEmpty else { return ([], nil) }
        // One distinct key per candidate, even if a fork has thousands of children.
        let key = #keyPath(HistoryOperationRecord.previousUndoKey)
        let request = NSFetchRequest<NSDictionary>(entityName: "HistoryOperationRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = [key]
        request.returnsDistinctResults = true
        request.predicate = HistoryOperationRecord.retainedGroups(in: history.scope, matching:
            NSPredicate(format: "%K == %@ AND %K IN %@", #keyPath(HistoryOperationRecord.kind),
                        "command", key, rows.compactMap { $0.commandID })).predicate
        request.fetchLimit = rows.count
        let parents = Set(try history.context.fetch(request).compactMap { $0[key] as? String })
        return (try rows.filter { !parents.contains($0.commandID ?? "") }.map(node), next)
    }

    private func commands(after sequence: Int64?, matching filter: NSPredicate?,
                          limit: Int, ascending: Bool = true) throws -> ([HistoryOperationRecord], Int64?) {
        let key = #keyPath(HistoryOperationRecord.sequence)
        let match = NSPredicate(format: ascending ? "%K == %@ AND %K > %@" : "%K == %@ AND %K < %@",
                                #keyPath(HistoryOperationRecord.kind), "command", key,
                                NSNumber(value: sequence ?? (ascending ? 0 : Int64.max)))
        let predicate = filter.map { NSCompoundPredicate(andPredicateWithSubpredicates: [match, $0]) } ?? match
        let request = HistoryOperationRecord.retainedGroups(in: history.scope, matching: predicate)
        request.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        request.fetchLimit = limit + 1
        var rows = try history.context.fetch(request)
        guard rows.count > limit else { return (rows, nil) }
        rows.removeLast()
        return (rows, rows.last?.sequence)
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

    private func group(_ id: UUID) throws -> HistoryOperationRecord {
        guard let row = try history.records.groupRecord(key: id.uuidString) else {
            throw HistoryFailure(.missingHistory, stage: .admission, disposition: .usable)
        }
        return row
    }

    private func command(at link: HistoryBranchLink) throws -> HistoryOperationRecord? {
        guard case .group(let id) = link else { return nil }
        return try group(id)
    }

    private func location(after row: HistoryOperationRecord) throws -> HistoryBranchLink {
        if row.kind == "command" { return .group(try row.uuid(row.commandID)) }
        guard let key = row.targetGroupID, let original = try history.records.groupRecord(key: key),
              original.kind == "command", original.sequence < row.sequence else { return .unavailable }
        switch row.kind {
        case "undo": return try parent(of: original)
        case "redo": return .group(try original.uuid(key))
        default: return .unavailable
        }
    }

    // Both rows name their last recorded acceptance. Only unrecorded work can leave
    // a gap strictly between that predecessor and the row itself.
    private func recordingBreak(after previous: Int64, before sequence: Int64) throws -> Bool {
        guard sequence > previous, previous >= 0 else { throw invalidMetadata }
        guard latestGap > previous else { return false }
        return try history.hasGap(lowerExclusive: previous, upperInclusive: sequence - 1)
    }

    private func parent(of row: HistoryOperationRecord) throws -> HistoryBranchLink {
        if let key = row.previousUndoKey {
            guard let parent = try history.records.groupRecord(key: key), parent.kind == "command",
                  parent.sequence < row.sequence else { return .unavailable }
            return .group(try parent.uuid(key))
        }
        if try recordingBreak(after: row.previousAcceptedSequence, before: row.sequence) {
            return .recordingBoundary
        }
        if row.previousAcceptedSequence == 0 { return .root }
        // An edit after Undo of the very first group also forks from the root.
        guard let previous = try history.acceptedGroup(at: row.previousAcceptedSequence), previous.kind == "undo",
              let target = previous.targetGroupID, let first = try history.records.groupRecord(key: target),
              first.previousAcceptedSequence == 0 else { return .unavailable }
        return .root
    }
}

private extension HistoryBranchReader {
    func checkpoints(after sequence: Int64?, limit: Int) throws -> ([HistoryBranchCheckpoint], Int64?) {
        // Project just the metadata. Fetching managed objects here would include full host state.
        let request = NSFetchRequest<NSDictionary>(entityName: "HistoryCheckpointRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["key", "sequence", "name", "recordedAt", "latestAcceptedSequence"]
        request.predicate = NSPredicate(format: "scopeKey == %@ AND sequence > %@",
                                        history.scope.uuidString, NSNumber(value: sequence ?? 0))
        request.sortDescriptors = [NSSortDescriptor(key: "sequence", ascending: true)]
        request.fetchLimit = limit + 1
        let rows = try history.context.fetch(request)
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
            } else if let group = try history.acceptedGroup(at: previous) {
                position = try location(after: group)
            } else {
                position = .unavailable
            }
            return HistoryBranchCheckpoint(info: info, position: position)
        }
        return (checkpoints, rows.count > limit ? checkpoints.last?.info.sequence : nil)
    }

    func gaps(after sequence: Int64?, limit: Int) throws -> ([ClosedRange<Int64>], Int64?) {
        let request = HistoryGapRecord.fetchRequest()
        let key = #keyPath(HistoryGapRecord.upperInclusiveSequence)
        request.predicate = NSPredicate(format: "%K == %@ AND %K > %@", #keyPath(HistoryGapRecord.scopeKey),
                                        history.scope.uuidString, key, NSNumber(value: sequence ?? 0))
        request.sortDescriptors = [NSSortDescriptor(key: key, ascending: true)]
        request.fetchLimit = limit + 1
        let rows = try history.context.fetch(request)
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
