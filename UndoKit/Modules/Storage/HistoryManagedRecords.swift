// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

#if SWIFT_PACKAGE
internal import UndoKitPersistence
#else
@_implementationOnly import UndoKitPersistence
#endif

typealias HistoryDatabase = UndoKitPersistence.HistoryDatabase
typealias HistoryRecords = UndoKitPersistence.HistoryRecords
typealias HistoryManagedRecord = UndoKitPersistence.HistoryManagedRecord
typealias HistoryScopeRecord = UndoKitPersistence.HistoryScopeRecord
typealias HistoryOperationRecord = UndoKitPersistence.HistoryOperationRecord
typealias HistoryActionRecord = UndoKitPersistence.HistoryActionRecord
typealias HistoryCheckpointRecord = UndoKitPersistence.HistoryCheckpointRecord
typealias HistoryStoreRecord = UndoKitPersistence.HistoryStoreRecord
typealias HistoryGapRecord = UndoKitPersistence.HistoryGapRecord
typealias HistoryHoldRecord = UndoKitPersistence.HistoryHoldRecord
typealias HistoryResourceRecord = UndoKitPersistence.HistoryResourceRecord
typealias HistoryRetiredCommandRecord = UndoKitPersistence.HistoryRetiredCommandRecord
typealias HistoryCleanupRecord = UndoKitPersistence.HistoryCleanupRecord

extension HistoryScopeRecord {
    func generationUUID() throws -> UUID { try uuid(generationID) }
}

extension NSManagedObject {
    func uuid(_ raw: String?) throws -> UUID {
        guard let raw, let value = UUID(uuidString: raw) else {
            throw HistoryFailure(.storage, stage: .reconciliation, disposition: .suspended)
        }
        return value
    }
}

extension HistoryStore {
    var context: NSManagedObjectContext { database.context }

    static func openDatabase(at url: URL, readOnly: Bool, standalone: Bool = false) throws -> HistoryDatabase {
        try withDatabaseErrors {
            try HistoryDatabase(at: url, readOnly: readOnly, standalone: standalone)
        }
    }

    static func withDatabaseErrors<Value>(_ operation: () throws -> Value) throws -> Value {
        do {
            return try operation()
        } catch let error as HistoryDatabaseError {
            let cause: HistoryFailureCause
            switch error.cause {
            case .compatibility: cause = .compatibility
            case .migrationRequired: cause = .migrationRequired
            case .corruptHistory: cause = .corruptHistory
            case .unavailableStore: cause = .unavailableStore
            case .cleanup:
                let detail = error.detail ?? "Unknown error"
                throw HistoryFailure(.storage, stage: .admission, disposition: .suspended,
                                     underlyingDescription: "Could not close failed store before cleanup: \(detail)")
            }
            throw HistoryFailure(cause, stage: .admission, disposition: .usable, underlyingDescription: error.detail)
        }
    }
}

extension HistoryEntry {
    init(_ row: HistoryOperationRecord) throws {
        self.init(groupID: try row.uuid(row.commandID), sequence: row.sequence,
                  kind: HistoryEntryKind(rawValue: row.kind ?? "") ?? .command,
                  sourceGroupID: row.targetGroupID.flatMap(UUID.init(uuidString:)),
                  compensationGroupID: row.compensationGroupID.flatMap(UUID.init(uuidString:)),
                  restorationOrigin: row.restorationOrigin.flatMap(UUID.init(uuidString:)),
                  memberCount: Int(row.memberCount), recordedAt: row.recordedAt ?? .distantPast)
    }
}
