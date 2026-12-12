// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
internal import UndoKitPersistence

enum HistoryMigrationCheckpoint {
    case converting, beforePublish, afterPublish, retiring
}

extension HistoryStore {
    static func migrate(
        from source: URL, to destination: URL, workingIdentity: UUID,
        checkpoint: (HistoryMigrationCheckpoint) throws -> Void
    ) async throws {
        do {
            // The persistence target owns file publication. This layer owns semantic conversion
            // and uses normal read-only registration checks to read the migration proof.
            try await StoreMigration.run(from: source, to: destination) { snapshot, converted, provenance in
                try convertV1(from: snapshot, to: converted, workingIdentity: workingIdentity,
                              provenance: provenance) {
                    try checkpoint(.converting)
                }
            } readProvenance: { url in
                try await migrationProvenance(at: url, workingIdentity: workingIdentity)
            } checkpoint: { phase in
                switch phase {
                case .beforePublish: try checkpoint(.beforePublish)
                case .afterPublish: try checkpoint(.afterPublish)
                case .retiring: try checkpoint(.retiring)
                }
            }
        } catch let failure as StoreMigration.Failure {
            throw failure.historyFailure
        } catch let failure as StoreFiles.Failure {
            throw failure.historyFailure
        }
    }

    private static func migrationProvenance(at url: URL, workingIdentity: UUID) async throws -> Data? {
        let proof = try await open(at: url, workingIdentity: workingIdentity, mode: .existing, access: .readOnly)
        let data = proof.database.migrationProvenance
        try await proof.close()
        return data
    }
}

private extension StoreMigration.Failure {
    var historyFailure: HistoryFailure {
        switch self {
        case .invalidPaths:
            HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
        case .conflict:
            HistoryFailure(.identityConflict, stage: .admission, disposition: .usable)
        case .sourceOwnerBusy:
            HistoryFailure(.busy, stage: .admission, disposition: .usable)
        case .sourceChanged:
            HistoryFailure(.busy, stage: .finalization, disposition: .usable)
        case .fileOperation(let description):
            HistoryFailure(.unavailableStore, stage: .finalization, disposition: .usable,
                           underlyingDescription: description)
        }
    }
}
