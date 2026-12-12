// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistoryStore {
    func validateHostReceipts(for scope: UUID, acceptedTokens: (UUID) throws -> Set<HistoryToken>?) throws {
        let history = HistoryScopeStorage(store: self, scope: scope, limits: limits)
        let scopeRow = try history.scopeRecord()
        let generation = try scopeRow.generationUUID()
        let mismatch = HistoryFailure(
            .identityConflict, stage: .admission, disposition: .suspended,
            underlyingDescription: "The document and history have different accepted receipts.")
        let receipts = try acceptedTokens(generation)
        // After a generation transition, an absent receipt set cannot prove the host adopted it.
        guard receipts != nil || !scopeRow.requiresGenerationBinding else { throw mismatch }
        var unaccounted = receipts ?? []

        // Read identities only. Retired receipts cover both pruned and recording-off commands.
        // A delivered command may already be in the document while its history save is pending.
        let stages = ["accepted", "acceptancePending", "deliveryStarted", "unresolved"]
        try database.visitReceipts(in: scope, generation: generation, stages: stages) { id, order, state in
            guard let id, let commandID = UUID(uuidString: id), let order else { throw mismatch }
            let token = HistoryToken(scope: scope, generation: generation, sequence: order, command: commandID)
            let present = unaccounted.remove(token) != nil
            guard present || state == "deliveryStarted" || state == "unresolved" else { throw mismatch }
        }
        guard unaccounted.isEmpty else { throw mismatch }
    }
}
