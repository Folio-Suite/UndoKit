// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// The current model's managed record extensions provide the typed fetch requests.
package protocol HistoryManagedRecord: NSManagedObject {
    static func fetchRequest() -> NSFetchRequest<Self>
}

// Core Data resolves these Objective-C names from the compiled model.

@objc(HistoryScopeRecord)
package final class HistoryScopeRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryOperationRecord)
package final class HistoryOperationRecord: NSManagedObject, HistoryManagedRecord {
    // Terminal no-effect receipts need identity and failure details for exact retries.
    package func discardExecutionMaterial() {
        preparedManifest = nil
        presentationPayload = nil
        presentationDigest = nil
        presentationFamily = nil
        presentationVersion = nil
    }

    package static func pending(in scope: UUID? = nil) -> NSFetchRequest<HistoryOperationRecord> {
        let request = fetchRequest()
        let stage = #keyPath(HistoryOperationRecord.stage)
        // Acceptance and rejection evidence can be durable while finalization is still pending.
        let unfinished = NSPredicate(format: "%K != %@ AND %K != %@ AND %K != %@",
            stage, "accepted", stage, "rejected", stage, "cancelled")
        if let scope {
            let scoped = NSPredicate(format: "%K == %@", #keyPath(HistoryOperationRecord.scopeKey), scope.uuidString)
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [scoped, unfinished])
        } else {
            request.predicate = unfinished
        }
        return request
    }

    // Only a finalized, durably recorded operation is a retained Undo Group.
    package static func retainedGroups(in scope: UUID, matching filter: NSPredicate? = nil)
        -> NSFetchRequest<HistoryOperationRecord> {
        let request = fetchRequest()
        let retained = NSPredicate(format: "%K == %@ AND %K == %@",
            #keyPath(HistoryOperationRecord.scopeKey), scope.uuidString,
            #keyPath(HistoryOperationRecord.stage), "accepted")
        request.predicate = filter.map {
            NSCompoundPredicate(andPredicateWithSubpredicates: [retained, $0])
        } ?? retained
        return request
    }
}

@objc(HistoryActionRecord)
package final class HistoryActionRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryCheckpointRecord)
package final class HistoryCheckpointRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryStoreRecord)
package final class HistoryStoreRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryGapRecord)
package final class HistoryGapRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryHoldRecord)
package final class HistoryHoldRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryResourceRecord)
package final class HistoryResourceRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryRetiredCommandRecord)
package final class HistoryRetiredCommandRecord: NSManagedObject, HistoryManagedRecord {
}

@objc(HistoryCleanupRecord)
package final class HistoryCleanupRecord: NSManagedObject, HistoryManagedRecord {
}
