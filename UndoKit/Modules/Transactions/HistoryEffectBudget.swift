// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

// The pre-commit check and authoritative receipt validation must agree. Count
// complete encoded members incrementally so a rejected proposal can stop early.
struct HistoryEffectBudget {
    let limit: Int
    private(set) var undoBytes = 0
    private(set) var redoBytes = 0
    private var resourceCount = 0
    private var resourceBytes = 0

    init(limit: Int) { self.limit = limit }

    static func accepts(_ effects: [HistoryEffect], limit: Int) -> Bool {
        var budget = HistoryEffectBudget(limit: limit)
        do {
            for effect in effects { try budget.include(effect) }
            return true
        } catch { return false }
    }

    mutating func include(_ effect: HistoryEffect) throws {
        guard effect.undo.data.count <= limit - undoBytes,
              effect.redo.data.count <= limit - redoBytes,
              effect.resources.count <= 10_000 - resourceCount else {
            throw HistoryFailure(.capacity, stage: .delivery, disposition: .usable)
        }
        guard HistoryScopeStorage.valid(effect.undo, limit: limit),
              HistoryScopeStorage.valid(effect.redo, limit: limit),
              HistoryScopeStorage.valid(effect.resources) else {
            throw HistoryFailure(.invalidInput, stage: .delivery, disposition: .usable)
        }
        let bytes = effect.resources.reduce(0) { total, reference in
            total + reference.objectKey.utf8.count + (reference.versionKey?.utf8.count ?? 0) + 64
        }
        guard bytes <= limit - resourceBytes else {
            throw HistoryFailure(.capacity, stage: .delivery, disposition: .usable)
        }
        undoBytes += effect.undo.data.count
        redoBytes += effect.redo.data.count
        resourceCount += effect.resources.count
        resourceBytes += bytes
    }
}
