// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// These declarations mirror HistoryV2. Keep them in sync when updating the current model.
// The model's Manual/None setting keeps managed properties out of the public Swift API.

extension HistoryActionRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryActionRecord> {
        NSFetchRequest<HistoryActionRecord>(entityName: "HistoryActionRecord")
    }

    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var kind: String?
    @NSManaged nonisolated var memberID: String?
    @NSManaged nonisolated var ordinal: Int64
    @NSManaged nonisolated var redoDigest: Data?
    @NSManaged nonisolated var redoFamily: Data?
    @NSManaged nonisolated var redoPayload: Data?
    @NSManaged nonisolated var redoVersion: Int64
    @NSManaged nonisolated var transactionKey: String?
    @NSManaged nonisolated var undoDigest: Data?
    @NSManaged nonisolated var undoFamily: Data?
    @NSManaged nonisolated var undoPayload: Data?
    @NSManaged nonisolated var undoVersion: Int64
    @NSManaged nonisolated var group: HistoryOperationRecord?
}

extension HistoryActionRecord: Identifiable {}

extension HistoryCheckpointRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryCheckpointRecord> {
        NSFetchRequest<HistoryCheckpointRecord>(entityName: "HistoryCheckpointRecord")
    }

    @NSManaged nonisolated var family: Data?
    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var latestAcceptedSequence: Int64
    @NSManaged nonisolated var name: String?
    @NSManaged nonisolated var recordedAt: Date?
    @NSManaged nonisolated var scopeKey: String?
    @NSManaged nonisolated var sequence: Int64
    @NSManaged nonisolated var state: Data?
    @NSManaged nonisolated var stateDigest: Data?
    @NSManaged nonisolated var version: Int64
}

extension HistoryCheckpointRecord: Identifiable {}

extension HistoryCleanupRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryCleanupRecord> {
        NSFetchRequest<HistoryCleanupRecord>(entityName: "HistoryCleanupRecord")
    }

    @NSManaged nonisolated var key: String?
}

extension HistoryCleanupRecord: Identifiable {}

extension HistoryGapRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryGapRecord> {
        NSFetchRequest<HistoryGapRecord>(entityName: "HistoryGapRecord")
    }

    @NSManaged nonisolated var generationID: String?
    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var lowerExclusiveSequence: Int64
    @NSManaged nonisolated var scopeKey: String?
    @NSManaged nonisolated var upperInclusiveSequence: Int64
}

extension HistoryGapRecord: Identifiable {}

extension HistoryHoldRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryHoldRecord> {
        NSFetchRequest<HistoryHoldRecord>(entityName: "HistoryHoldRecord")
    }

    @NSManaged nonisolated var checkpointID: String?
    @NSManaged nonisolated var generationID: String?
    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var kind: String?
    @NSManaged nonisolated var lowerSequence: NSNumber?
    @NSManaged nonisolated var scopeKey: String?
    @NSManaged nonisolated var upperSequence: NSNumber?
}

extension HistoryHoldRecord: Identifiable {}

extension HistoryOperationRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryOperationRecord> {
        NSFetchRequest<HistoryOperationRecord>(entityName: "HistoryOperationRecord")
    }

    @NSManaged nonisolated var commandID: String?
    @NSManaged nonisolated var compensationGroupID: String?
    @NSManaged nonisolated var failureCause: String?
    @NSManaged nonisolated var failureDescription: String?
    @NSManaged nonisolated var failureStage: String?
    @NSManaged nonisolated var fingerprint: Data?
    @NSManaged nonisolated var generationID: String?
    @NSManaged nonisolated var kind: String?
    @NSManaged nonisolated var memberCount: Int64
    @NSManaged nonisolated var nextRedoKey: String?
    @NSManaged nonisolated var preparedManifest: Data?
    @NSManaged nonisolated var presentationDigest: Data?
    @NSManaged nonisolated var presentationFamily: Data?
    @NSManaged nonisolated var presentationPayload: Data?
    @NSManaged nonisolated var presentationVersion: NSNumber?
    @NSManaged nonisolated var previousAcceptedSequence: Int64
    @NSManaged nonisolated var previousUndoKey: String?
    @NSManaged nonisolated var recordedAt: Date?
    @NSManaged nonisolated var recordsAction: Bool
    @NSManaged nonisolated var restorationOrigin: String?
    @NSManaged nonisolated var scopeKey: String?
    @NSManaged nonisolated var sequence: Int64
    @NSManaged nonisolated var stage: String?
    @NSManaged nonisolated var state: String?
    @NSManaged nonisolated var targetGroupID: String?
    @NSManaged nonisolated var actions: NSSet?
}

extension HistoryOperationRecord {
    @objc(addActionsObject:)
    @NSManaged nonisolated func addToActions(_ value: HistoryActionRecord)

    @objc(removeActionsObject:)
    @NSManaged nonisolated func removeFromActions(_ value: HistoryActionRecord)

    @objc(addActions:)
    @NSManaged nonisolated func addToActions(_ values: NSSet)

    @objc(removeActions:)
    @NSManaged nonisolated func removeFromActions(_ values: NSSet)
}

extension HistoryOperationRecord: Identifiable {}

extension HistoryResourceRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryResourceRecord> {
        NSFetchRequest<HistoryResourceRecord>(entityName: "HistoryResourceRecord")
    }

    @NSManaged nonisolated var objectKey: String?
    @NSManaged nonisolated var ownerKey: String?
    @NSManaged nonisolated var ownerType: String?
    @NSManaged nonisolated var storeID: String?
    @NSManaged nonisolated var versionKey: String?
}

extension HistoryResourceRecord: Identifiable {}

extension HistoryRetiredCommandRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryRetiredCommandRecord> {
        NSFetchRequest<HistoryRetiredCommandRecord>(entityName: "HistoryRetiredCommandRecord")
    }

    @NSManaged nonisolated var commandID: String?
    @NSManaged nonisolated var fingerprint: Data?
    @NSManaged nonisolated var generationID: String?
    @NSManaged nonisolated var groupID: String?
    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var scopeKey: String?
    @NSManaged nonisolated var sequence: Int64
}

extension HistoryRetiredCommandRecord: Identifiable {}

extension HistoryScopeRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryScopeRecord> {
        NSFetchRequest<HistoryScopeRecord>(entityName: "HistoryScopeRecord")
    }

    @NSManaged nonisolated var undoHeadKey: String?
    @NSManaged nonisolated var redoHeadKey: String?
    @NSManaged nonisolated var redoDepth: Int64
    @NSManaged nonisolated var positionTracked: Bool
    @NSManaged nonisolated var committedVersion: Int64
    @NSManaged nonisolated var currentBaselineSequence: Int64
    @NSManaged nonisolated var generationID: String?
    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var latestAcceptedSequence: Int64
    @NSManaged nonisolated var nextSequence: Int64
    @NSManaged nonisolated var offStartSequence: Int64
    @NSManaged nonisolated var recordingEnabled: Bool
    @NSManaged nonisolated var requiresGenerationBinding: Bool
    @NSManaged nonisolated var suspended: Bool
    @NSManaged nonisolated var undoFloorSequence: Int64
    @NSManaged nonisolated var workingID: String?
}

extension HistoryScopeRecord: Identifiable {}

extension HistoryStoreRecord {
    @nonobjc static func fetchRequest() -> NSFetchRequest<HistoryStoreRecord> {
        NSFetchRequest<HistoryStoreRecord>(entityName: "HistoryStoreRecord")
    }

    @NSManaged nonisolated var key: String?
    @NSManaged nonisolated var storeID: String?
    @NSManaged nonisolated var workingID: String?
}

extension HistoryStoreRecord: Identifiable {}
