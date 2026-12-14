// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension V1Conversion {
    func convertReceipt(_ row: NSManagedObject) throws {
        let history = try scope(for: row)
        let key = try reserveCommand(on: row, in: history)
        let sequence = try row.v1Integer("sequence")
        retiredKeys[key] = sequence
        scopes[history.scope.uuidString]?.retiredSequences.insert(sequence)
        scopes[history.scope.uuidString]?.acceptedSequences.insert(sequence)
        _ = try copy(row)
    }

    func convertCheckpoint(_ old: NSManagedObject) throws {
        let history = try scope(for: old)
        try reserveSequence(on: old, in: history)
        let key = try history.records.transactionKey(old.v1ID("key"))
        let seq = try old.v1Integer("sequence")
        let previous = try old.v1Integer("latestAcceptedSequence")
        guard checkpoints.insert(key).inserted, (0..<seq).contains(previous)
        else { throw Self.invalid("checkpoint position") }
        scopes[history.scope.uuidString]?.predecessors[seq] = previous
        let payload = try legacyPayload(old, family: "family", version: "version", data: "state", digest: "stateDigest")
        guard let checkpoint = try copy(old, excluding: ["family", "stateDigest"]) as? HistoryCheckpointRecord
        else { throw Self.invalid("checkpoint") }
        checkpoint.family = Data(payload.family.utf8)
        checkpoint.stateDigest = history.checkpointDigest(payload)
        dirtyBytes += payload.data.count
    }

    func convertGap(_ row: NSManagedObject) throws {
        let history = try scope(for: row)
        _ = try row.v1ID("key")
        let lower = try row.v1Integer("lowerExclusiveSequence"), upper = try row.v1Integer("upperInclusiveSequence")
        // Both V1 prune and Recording Off write one gap for each independent retired receipt.
        guard upper > 0, lower == upper - 1,
              scopes[history.scope.uuidString]?.retiredSequences.remove(upper) != nil
        else { throw Self.invalid("gap without retired receipt") }
        _ = try copy(row)
    }

    func convertHold(_ row: NSManagedObject) throws {
        let history = try scope(for: row)
        _ = try row.v1ID("key")
        switch row.v1String("kind") {
        case "state":
            guard try checkpoints.contains(history.records.transactionKey(row.v1ID("checkpointID"))),
                  row.value(forKey: "lowerSequence") == nil, row.value(forKey: "upperSequence") == nil
            else { throw Self.invalid("state hold") }
        case "detail":
            let lower = try row.v1Integer("lowerSequence"), upper = try row.v1Integer("upperSequence")
            guard row.value(forKey: "checkpointID") == nil, lower > 0, upper >= lower,
                  let next = scopes[history.scope.uuidString]?.nextSequence, upper < next
            else { throw Self.invalid("detail hold") }
        default: throw Self.invalid("hold kind")
        }
        _ = try copy(row)
    }

    func convertResource(_ old: NSManagedObject) throws {
        _ = try old.v1ID("key")
        _ = try old.v1ID("storeID")
        guard let owner = old.v1String("ownerKey"), let type = old.v1String("ownerType"),
              let object = old.v1String("objectKey"), !object.isEmpty, !object.contains("\0"),
              object.utf8.count <= 512 else { throw Self.invalid("resource reference") }
        let version = old.v1String("versionKey") ?? ""
        guard !version.contains("\0"), version.utf8.count <= 256 else { throw Self.invalid("resource version") }
        let newOwner: String
        if let mapped = resourceOwners[owner], mapped.type == type {
            newOwner = mapped.key
        } else if type == "checkpoint", checkpoints.contains(owner) {
            newOwner = owner
        } else if type == "session" {
            // An Off acceptance can leave session references until the session closes. Its only
            // durable receipt has no member UUID. The scope-prefixed ownership is still exact.
            let parts = owner.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3, let ordinal = Int(parts[2]), (0..<1000).contains(ordinal),
                  String(ordinal) == parts[2], retiredKeys[parts.prefix(2).joined(separator: ":")] != nil
            else { throw Self.invalid("retired session resource owner") }
            newOwner = owner
        } else {
            throw Self.invalid("resource owner")
        }
        let row = try copy(old, excluding: ["key", "ownerKey", "versionKey"])
        row.setValue(newOwner, forKey: "ownerKey")
        row.setValue(version, forKey: "versionKey")
    }

    /// Reconstruct the ordinary linear cursor from the V1 authoritative state. Histories with
    /// recording boundaries, pruning or invalidation use the same eligibility query V1 used.
    func rebuildPosition(in history: HistoryScopeStorage) throws {
        let scope = try history.scopeRecord()
        scope.positionTracked = false
        guard scope.recordingEnabled, scope.offStartSequence == 0, scope.undoFloorSequence == 0 else { return }
        let gaps = HistoryGapRecord.fetchRequest()
        gaps.predicate = NSPredicate(format: "scopeKey == %@", history.scope.uuidString)
        gaps.fetchLimit = 1
        guard try destination.count(for: gaps) == 0 else { return }
        let request = NSFetchRequest<NSDictionary>(entityName: "HistoryOperationRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["commandID", "state"]
        request.predicate = NSPredicate(format: "scopeKey == %@ AND stage == %@ AND kind == %@ AND state != %@",
                                        history.scope.uuidString, "accepted", "command", "branched")
        request.sortDescriptors = [NSSortDescriptor(key: "sequence", ascending: true)]
        let rows = try destination.fetch(request)
        var ids: [String] = [], applied = 0
        // A linear position has an applied prefix followed by an undone suffix. Preserve the
        // eligibility query when the persisted states cannot be represented by those two heads.
        for row in rows {
            guard let id = row["commandID"] as? String, let state = row["state"] as? String
            else { throw Self.invalid("position") }
            switch state {
            case "applied" where applied == ids.count: applied += 1
            case "undone": break
            default: return
            }
            ids.append(id)
        }
        scope.undoHeadKey = applied > 0 ? ids[applied - 1] : nil
        scope.redoHeadKey = applied < ids.count ? ids[applied] : nil
        scope.redoDepth = Int64(ids.count - applied)
        scope.positionTracked = true
        try writePositionLinks(for: ids, applied: applied, in: history)
    }

    private func writePositionLinks(for ids: [String], applied: Int, in history: HistoryScopeStorage) throws {
        for start in stride(from: 0, to: ids.count, by: 128) {
            let batch = ids[start..<min(start + 128, ids.count)]
            let predicate = NSPredicate(format: "scopeKey == %@ AND commandID IN %@", history.scope.uuidString,
                                        Array(batch))
            let operations = try history.records.fetch(HistoryOperationRecord.self,
                predicate: predicate, sort: [NSSortDescriptor(key: "sequence", ascending: true)])
            guard operations.count == batch.count else { throw Self.invalid("position links") }
            for (index, operation) in zip(batch.indices, operations) {
                guard operation.commandID == ids[index] else { throw Self.invalid("position order") }
                operation.previousUndoKey = index > 0 ? ids[index - 1] : nil
                operation.nextRedoKey = index >= applied && index + 1 < ids.count ? ids[index + 1] : nil
            }
            try flush()
        }
    }
}
