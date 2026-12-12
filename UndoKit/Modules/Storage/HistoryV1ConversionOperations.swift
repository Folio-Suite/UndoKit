// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import CryptoKit
import Foundation

extension V1Conversion {
    func convertTransaction(_ old: NSManagedObject) throws {
        let history = try scope(for: old)
        let key = try reserveCommand(on: old, in: history)
        let stages = [
            "prepared", "deliveryStarted", "unresolved", "acceptancePending", "rejectionPending",
            "accepted", "rejected", "cancelled",
        ]
        guard let stage = old.v1String("stage"), stages.contains(stage),
              let kind = old.v1String("kind").flatMap(HistoryDeliveryKind.init(rawValue:)),
              try (1...1000).contains(old.v1Integer("memberCount")),
              (old.v1String("targetGroupID") == nil) == (kind == .command)
        else { throw Self.invalid("transaction stage, kind or member count") }
        for field in ["targetGroupID", "restorationOrigin"] where old.value(forKey: field) != nil {
            _ = try old.v1ID(field)
        }
        try validateFailure(on: old, stage: stage)
        let operation = history.records.insert(HistoryOperationRecord.self)
        try copyAttributes(from: old, to: operation, excluding: [
            "key", "groupID", "presentationFamily", "presentationVersion", "presentationPayload", "presentationDigest",
        ])
        let members = try orderedChildren(of: old, relationship: "members")
        memberCount += members.count
        if stage == "accepted" {
            // A finalized V1 transaction and its group become one V2 operation.
            guard operation.recordsAction, members.isEmpty, let entry = groups.removeValue(forKey: key)
            else { throw Self.invalid("accepted group") }
            let group = try source.existingObject(with: entry.objectID)
            try convertGroup(group, transaction: old, operation: operation, history: history, key: key)
            return
        }
        // A group for a non-published transaction is left in the map and rejected by the final count.
        if stage == "rejected" {
            guard members.isEmpty, old.value(forKey: "presentationPayload") == nil,
                  old.value(forKey: "presentationDigest") == nil else {
                throw Self.invalid("rejected transaction material")
            }
            return
        }
        try copyPresentation(from: old, to: operation, history: history)
        try convertPreparedMembers(members, on: operation, key: key, history: history)
    }

    private func convertPreparedMembers(_ members: [NSManagedObject], on operation: HistoryOperationRecord,
                                        key: String, history: HistoryScopeStorage) throws {
        guard members.count == operation.memberCount else { throw Self.invalid("prepared group cardinality") }
        var inputs: [HistoryMember] = [], ids: Set<UUID> = []
        var inputBytes = 0, effectBytes = 0
        for (index, member) in members.enumerated() {
            let binding = try validateMember(member, ordinal: index, key: key, seen: &ids)
            let payload = try legacyPayload(member, family: "family", version: "version", data: "payload",
                                            digest: "payloadDigest")
            inputBytes += payload.data.count
            guard inputBytes <= 64 * 1024 * 1024 else { throw Self.invalid("prepared group bytes") }
            inputs.append(HistoryMember(id: binding.id, payload: payload))
            if operation.stage == "acceptancePending" {
                // Accepted effects can be durable before finalization publishes their group.
                try convertEffects(member, binding: binding, operation: operation, history: history,
                                   totalBytes: &effectBytes)
            } else {
                for role in ["undo", "redo"] {
                    guard ["Family", "Version", "Payload", "Digest"].allSatisfy({
                        member.value(forKey: role + $0) == nil
                    }) else { throw Self.invalid("effects without acceptance evidence") }
                }
            }
        }
        // V1 left the prepared inputs on a terminal cancellation. V2 retries return its recorded failure.
        if operation.stage == "cancelled" {
            operation.discardExecutionMaterial()
        } else {
            try history.prepareManifest(inputs, on: operation)
            dirtyBytes += inputBytes
        }
    }

    private func validateFailure(on row: NSManagedObject, stage: String) throws {
        let cause = row.v1String("failureCause"), failureStage = row.v1String("failureStage")
        if cause != nil || failureStage != nil || row.v1String("failureDescription") != nil {
            guard stage == "cancelled", cause.flatMap(HistoryFailureCause.init(rawValue:)) != nil,
                  failureStage.flatMap(HistoryFailureStage.init(rawValue:)) != nil else {
                throw Self.invalid("recorded failure")
            }
        }
    }

    private func convertGroup(_ old: NSManagedObject, transaction: NSManagedObject, operation: HistoryOperationRecord,
                              history: HistoryScopeStorage, key: String) throws {
        let sequence = operation.sequence
        let states = operation.kind == "command" ? ["applied", "undone", "branched", "invalid"] : ["historical"]
        let version = transaction.value(forKey: "presentationVersion") as? NSNumber
        guard old.v1String("kind") == operation.kind, try old.v1Integer("memberCount") == operation.memberCount,
              try old.v1Integer("sequence") == sequence,
              old.value(forKey: "recordedAt") as? Date == operation.recordedAt,
              old.v1String("sourceGroupID") == operation.targetGroupID,
              old.v1String("restorationOrigin") == operation.restorationOrigin,
              old.v1String("presentationFamily") == transaction.v1String("presentationFamily"),
              old.value(forKey: "presentationVersion") as? NSNumber == version,
              transaction.value(forKey: "presentationPayload") == nil,
              transaction.value(forKey: "presentationDigest") == nil,
              let state = old.v1String("state"), states.contains(state)
        else { throw Self.invalid("transaction/group disagreement") }
        operation.previousAcceptedSequence = try old.v1Integer("previousAcceptedSequence")
        guard (0..<sequence).contains(operation.previousAcceptedSequence) else { throw Self.invalid("predecessor") }
        if old.value(forKey: "compensationGroupID") != nil {
            operation.compensationGroupID = try old.v1ID("compensationGroupID").uuidString
        }
        guard (operation.kind == "redo") == (operation.compensationGroupID != nil)
        else { throw Self.invalid("compensation") }
        let scope = history.scope.uuidString
        scopes[scope]?.predecessors[sequence] = operation.previousAcceptedSequence
        scopes[scope]?.groupSequences.insert(sequence)
        scopes[scope]?.acceptedSequences.insert(sequence)
        operation.state = state
        try copyPresentation(from: old, to: operation, history: history)
        let actions = try orderedChildren(of: old, relationship: "actions")
        guard actions.count == operation.memberCount else { throw Self.invalid("accepted group cardinality") }
        actionCount += actions.count
        var ids: Set<UUID> = [], effectBytes = 0
        for (index, action) in actions.enumerated() {
            let binding = try validateMember(action, ordinal: index, key: key, seen: &ids)
            guard action.v1String("kind") == operation.kind, action.v1String("transactionKey") == key
            else { throw Self.invalid("action binding") }
            try convertEffects(action, binding: binding, operation: operation, history: history,
                               totalBytes: &effectBytes)
        }
    }

    private func orderedChildren(of row: NSManagedObject, relationship: String) throws -> [NSManagedObject] {
        guard let children = row.value(forKey: relationship) as? Set<NSManagedObject>, children.count <= 1000
        else { throw Self.invalid(relationship) }
        return try children.map { (try $0.v1Integer("ordinal"), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private struct MemberBinding {
        let id: UUID
        let ordinal: Int
        let transactionKey: String
        var legacyKey: String { "\(transactionKey):\(ordinal)" }
        // V2 binds compensation bytes and reference ownership to the original member identity.
        var actionKey: String { legacyKey + ":" + id.uuidString }
    }

    private func validateMember(_ row: NSManagedObject, ordinal: Int, key: String,
                                seen: inout Set<UUID>) throws -> MemberBinding {
        let binding = try MemberBinding(id: row.v1ID("memberID"), ordinal: ordinal, transactionKey: key)
        guard seen.insert(binding.id).inserted, try row.v1Integer("ordinal") == Int64(ordinal),
              row.v1String("key") == binding.legacyKey else { throw Self.invalid("ordered member identity") }
        return binding
    }

    private func convertEffects(_ old: NSManagedObject, binding: MemberBinding, operation: HistoryOperationRecord,
                                history: HistoryScopeStorage, totalBytes: inout Int) throws {
        let action = history.records.insert(HistoryActionRecord.self)
        action.group = operation
        action.transactionKey = binding.transactionKey
        action.kind = operation.kind
        action.key = binding.actionKey
        action.ordinal = Int64(binding.ordinal)
        action.memberID = binding.id.uuidString
        for (name, role): (String, HistoryScopeStorage.CompensationPayloadRole) in [("undo", .undo), ("redo", .redo)] {
            let payload = try legacyPayload(old, family: name + "Family", version: name + "Version",
                                            data: name + "Payload", digest: name + "Digest")
            totalBytes += payload.data.count
            guard totalBytes <= 128 * 1024 * 1024 else { throw Self.invalid("group effect bytes") }
            history.put(payload, on: action, role: role)
            dirtyBytes += payload.data.count
        }
        if referencedOwners.contains(binding.legacyKey) {
            resourceOwners[binding.legacyKey] = (operation.recordsAction ? "action" : "session", binding.actionKey)
        }
    }

    private func copyPresentation(from old: NSManagedObject, to operation: HistoryOperationRecord,
                                  history: HistoryScopeStorage) throws {
        let keys = ["presentationFamily", "presentationVersion", "presentationPayload", "presentationDigest"]
        if keys.allSatisfy({ old.value(forKey: $0) == nil }) { return }
        let value = try legacyPayload(old, family: keys[0], version: keys[1], data: keys[2], digest: keys[3])
        guard value.data.count <= 4096 else { throw Self.invalid("presentation size") }
        history.putPresentation(value, on: operation)
    }

    /// Verify the published V1 checksum before binding the same opaque bytes to the V2 representation.
    func legacyPayload(_ row: NSManagedObject, family: String, version: String, data: String,
                       digest: String) throws -> HistoryPayload {
        let number = try row.v1Integer(version)
        guard let name = row.v1String(family), (1...256).contains(name.utf8.count), number > 0,
              let bytes = row.value(forKey: data) as? Data, bytes.count <= 64 * 1024 * 1024,
              let expected = row.value(forKey: digest) as? Data else { throw Self.invalid(data) }
        var hash = SHA256()
        hash.update(data: Data((name + "\0" + String(number) + "\0").utf8))
        hash.update(data: bytes)
        guard expected.elementsEqual(hash.finalize()) else { throw Self.invalid(digest) }
        return HistoryPayload(family: name, version: Int(number), data: bytes)
    }
}
