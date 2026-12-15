// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension HistoryTransactionCoordinator {
    func updateSnapshot() {
        if store.writeFailed {
            publishSnapshot(canUndo: false, canRedo: false, isSuspended: true,
                            hasPending: hasPending,
                            generation: snapshot.generation)
            return
        }
        guard !closed else {
            publishSnapshot(canUndo: false, canRedo: false,
                            isSuspended: snapshot.isSuspended, hasPending: false,
                            generation: snapshot.generation)
            return
        }
        do { try refreshSnapshot() } catch { suspend() }
    }

    func refreshSnapshot() throws {
        let row = try history.scopeRecord()
        let suspended = row.suspended
        let available = !suspended && !store.writeFailed && !closing && !closed && !store.closing
        let undo: UUID?
        let redo: UUID?
        if !available {
            undo = nil
            redo = nil
        } else if history.tracksHeads(row) && effectReader == nil && sessionStartSequence == 1 {
            // No earlier session could have written a group under different limits,
            // and no typed reader can disqualify a stored head.
            undo = try history.undoHead(row).map { try row.uuid($0) }
            redo = try row.redoHeadKey.map { try row.uuid($0) }
        } else {
            let retained = try history.positionGroups()
            // Recompute after every position change. Undoing a readable edit may uncover an
            // older encoding for which this host has no decoder.
            func eligible(_ kind: HistoryDeliveryKind) throws -> UUID? {
                switch positionPolicy.eligibleInverse(for: kind, retained: retained) {
                case .none: return nil
                case .session(let group): return group.id
                case .retained(let group):
                    if group.sequence < sessionStartSequence && !fitsInverseBudget(group, kind: kind) { return nil }
                    if let effectReader, try !effectReader(inverseMembers(for: group, kind: kind)) { return nil }
                    return try group.uuid(group.commandID)
                }
            }
            undo = try eligible(.undo)
            redo = try eligible(.redo)
        }
        inverseIDs = (undo, redo)
        publishSnapshot(canUndo: undo != nil, canRedo: redo != nil,
                        isSuspended: suspended || store.writeFailed,
                        hasPending: hasPending,
                        generation: try row.uuid(row.generationID))
    }

    // Older writers allowed asymmetric groups. Respect today's Command limits
    // without rewriting that evidence or skipping past an ineligible group.
    private func fitsInverseBudget(_ group: HistoryOperationRecord, kind: HistoryDeliveryKind) -> Bool {
        guard group.memberCount <= limits.maxMembers else { return false }
        var remaining = limits.maxPayloadBytes
        for case let action as HistoryActionRecord in group.actions ?? [] {
            remaining -= (kind == .undo ? action.undoPayload : action.redoPayload)?.count ?? 0
            if remaining < 0 { return false }
        }
        return true
    }

    func suspend() {
        context.rollback()
        if let row = try? history.scopeRecord() {
            row.suspended = true
            try? history.saveContext()
        }
        publishSnapshot(canUndo: false, canRedo: false, isSuspended: true,
                        hasPending: hasPending,
                        generation: (try? history.scopeRecord().generationUUID()) ?? snapshot.generation)
    }

    func checkAvailableInverses(_ check: ([HistoryMember]) throws -> Void) throws {
        let retained = try history.positionGroups()
        for kind in [HistoryDeliveryKind.undo, .redo] {
            if case .retained(let group) = positionPolicy.eligibleInverse(for: kind, retained: retained) {
                try check(inverseMembers(for: group, kind: kind))
            }
        }
    }

    func unsuspend() throws {
        let row = try history.scopeRecord()
        if row.suspended {
            if row.positionTracked {
                // A settled transaction queue alone cannot resolve a damaged position.
                if let undo = try history.headGroup(key: row.undoHeadKey, state: "applied") {
                    _ = try inverseMembers(for: undo, kind: .undo)
                }
                if let redo = try history.headGroup(key: row.redoHeadKey, state: "undone") {
                    _ = try inverseMembers(for: redo, kind: .redo)
                }
            }
            if !history.tracksHeads(row) { try checkAvailableInverses { _ in } }
            row.suspended = false
            try history.saveContext()
        }
        updateSnapshot()
    }

    func publishSnapshot(canUndo: Bool, canRedo: Bool, isSuspended: Bool,
                         hasPending: Bool, generation: UUID?) {
        let candidate = HistorySnapshot(canUndo: canUndo, canRedo: canRedo,
                                        isSuspended: isSuspended, hasPending: hasPending,
                                        scope: scope, generation: generation, version: snapshot.version)
        guard candidate != snapshot else { return }
        let value = HistorySnapshot(canUndo: canUndo, canRedo: canRedo,
                                    isSuspended: isSuspended, hasPending: hasPending,
                                    scope: scope, generation: generation, version: snapshot.version + 1)
        snapshot = value
        snapshotDidChange?(value)
    }
}
