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
        let canUndo: Bool
        let canRedo: Bool
        if history.tracksHeads(row) {
            canUndo = history.undoHead(row) != nil
            canRedo = row.redoHeadKey != nil
        } else {
            let retained = try history.positionGroups()
            canUndo = positionPolicy.eligibleInverse(for: .undo, retained: retained) != nil
            canRedo = positionPolicy.eligibleInverse(for: .redo, retained: retained) != nil
        }
        publishSnapshot(canUndo: available && canUndo, canRedo: available && canRedo,
                        isSuspended: suspended || store.writeFailed,
                        hasPending: hasPending,
                        generation: try row.uuid(row.generationID))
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
