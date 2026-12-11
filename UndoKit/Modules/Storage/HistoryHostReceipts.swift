// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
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
        guard receipts != nil || !scopeRow.requiresGenerationBinding else { throw mismatch }
        var unaccounted = receipts ?? []

        // Read identities only. Retired receipts cover both pruned and recording-off commands.
        // A delivered command may already be in the document while its history save is pending.
        for record in [HistoryTransactionRecord.self, HistoryRetiredCommandRecord.self] as [NSManagedObject.Type] {
            let request = NSFetchRequest<NSDictionary>(entityName: NSStringFromClass(record))
            let command = #keyPath(HistoryTransactionRecord.commandID)
            let sequence = #keyPath(HistoryTransactionRecord.sequence)
            let stage = #keyPath(HistoryTransactionRecord.stage)
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = [command, sequence]
            let inScope = NSPredicate(format: "%K == %@ AND %K == %@",
                                      #keyPath(HistoryTransactionRecord.scopeKey), scope.uuidString,
                                      #keyPath(HistoryTransactionRecord.generationID), generation.uuidString)
            request.predicate = inScope
            if record == HistoryTransactionRecord.self {
                request.propertiesToFetch?.append(stage)
                let stages = ["accepted", "acceptancePending", "deliveryStarted", "unresolved"]
                let delivered = NSPredicate(format: "%K IN %@", stage, stages)
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [inScope, delivered])
            }
            for row in try context.fetch(request) {
                guard let id = row[command] as? String, let commandID = UUID(uuidString: id),
                      let order = row[sequence] as? Int64 else { throw mismatch }
                let token = HistoryToken(scope: scope, generation: generation, sequence: order, command: commandID)
                let present = unaccounted.remove(token) != nil
                let state = row[stage] as? String
                guard present || state == "deliveryStarted" || state == "unresolved" else { throw mismatch }
            }
        }
        guard unaccounted.isEmpty else { throw mismatch }
    }
}
