// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import CoreData
import Darwin
import Foundation
@testable import UndoKit

private func fixed(_ n: Int) -> UUID {
    UUID(uuidString: String(format: "CAFEFFFF-0000-4000-8000-%012X", n))!
}

@MainActor private func request(_ id: Int, _ values: [Int]) -> HistoryCommand {
    HistoryCommand(id: fixed(id), fingerprint: Data(values.map(String.init).joined(separator: ",").utf8),
                   members: values.enumerated().map {
        HistoryMember(id: fixed(id * 10 + $0.offset + 1000), payload: ParityHost.payload($0.element))
    })
}

private func accepted(_ result: HistoryResult) throws -> HistoryReceipt {
    guard case .accepted(let receipt) = result else { throw ParityError("Expected acceptance: \(result)") }
    return receipt
}

@MainActor private final class Store {
    static let working = fixed(1)
    static let mainScope = fixed(2)
    static let otherScope = fixed(3)
    static let resourceStore = fixed(4)
    let host: ParityHost
    #if DIRECT_ENGINE_PARITY
    let engine: DirectStore
    var readyToUndo: Bool { engine.canUndo }
    var readyToRedo: Bool { engine.canRedo }
    var suspended: Bool { engine.isSuspended }
    #else
    let core: HistoryStore
    let engine: HistoryEngine
    var readyToUndo: Bool { engine.snapshot.canUndo }
    var readyToRedo: Bool { engine.snapshot.canRedo }
    var suspended: Bool { engine.snapshot.isSuspended }
    #endif

    init(_ directory: URL, create: Bool, foreign: Bool = false, crashStage: String? = nil,
         identitiesOnly: Bool = false, publishedIDs: Bool = false, recordingOffFixture: Bool = false) async throws {
        let url = directory.appendingPathComponent("History.sqlite")
        let scope = publishedIDs ? UUID(uuidString: "02A65AD2-FBDD-40C8-82B5-479D50FB475B")! :
            (foreign ? Self.otherScope : Self.mainScope)
        let working = publishedIDs ? UUID(uuidString: "6D7AB729-5526-489B-A9A7-38E020397862")! : Self.working
        let host = try ParityHost(url: directory.appendingPathComponent(foreign ? "foreign.json" : "host.json"),
                                  resource: Self.ref(scope))
        self.host = host
        host.fullOutcomeAvailable = !identitiesOnly
        let limits = HistoryLimits(maxUndoGroups: recordingOffFixture ? 4 : 1)
        #if DIRECT_ENGINE_PARITY
        engine = try await DirectStore.open(url: url, create: create, scope: scope, working: working,
                                            host: host, limits: limits, acceptedTokens: host.tokens,
                                            onCommit: { if $0 == crashStage { _exit($0 == "prepared" ? 76 : 78) } })
        #else
        let newFile = !FileManager.default.fileExists(atPath: url.path)
        let mode: HistoryOpenMode = create && newFile ? .create : .existing
        let opening = HistoryStore.Opening(workingIdentity: working, mode: mode, limits: limits)
        core = try await HistoryStore.open(at: url, opening: opening, access: .readWrite) { inspected in
            if !create { try inspected.validateHostReceipts(for: scope, acceptedTokens: host.tokens) }
        }
        engine = try await core.openScope(scope, mode: create ? .create : .existing, host: host)
        if let crashStage {
            _ = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextDidSave,
                                                         object: nil, queue: nil) { event in
                let updated = event.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? []
                let inserted = event.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> ?? []
                if updated.union(inserted).contains(where: { $0.entity.name == "HistoryOperationRecord" &&
                    $0.value(forKey: "stage") as? String == crashStage }) { _exit(crashStage == "prepared" ? 76 : 78) }
            }
        }
        #endif
    }

    static func ref(_ scope: UUID) -> HistoryObjectReference {
        HistoryObjectReference(storeID: resourceStore, objectKey: scope.uuidString, versionKey: "1")
    }

    static let sharedReferences = [
        HistoryObjectReference(storeID: fixed(6), objectKey: "same", versionKey: nil),
        HistoryObjectReference(storeID: fixed(6), objectKey: "same", versionKey: "2"),
        HistoryObjectReference(storeID: fixed(6), objectKey: "zzz", versionKey: nil),
        HistoryObjectReference(storeID: fixed(7), objectKey: "same", versionKey: nil)
    ]

    #if !DIRECT_ENGINE_PARITY
    func checkResourcePages(count: Int) throws {
        for id in [fixed(6), fixed(7), fixed(8)] {
            var cursor: HistoryObjectReference?
            var seen: [HistoryObjectReference] = []
            repeat {
                let page = try core.requiredObjects(in: id, after: cursor, limit: 1)
                try requireParity(page.objects.count <= 1 && page.objects.allSatisfy { $0.referenceCount == count },
                                  "Wrong grouped reference count")
                seen += page.objects.map(\.reference)
                cursor = page.nextCursor
                try requireParity(seen.count <= Self.sharedReferences.count, "Resource cursor loop")
            } while cursor != nil
            let expected = Self.sharedReferences.filter { $0.storeID == id }
            try requireParity(seen == expected, "Missing, duplicated, or out-of-order resource")
        }
    }
    #endif

    func entries() throws -> [HistoryEntry] {
        #if DIRECT_ENGINE_PARITY
        return try engine.entries()
        #else
        return try engine.historyPage(limit: 100)
        #endif
    }

    func resources() throws -> Set<HistoryObjectReference> {
        #if DIRECT_ENGINE_PARITY
        return try engine.resources()
        #else
        return Set(try core.requiredObjects(in: Self.resourceStore, limit: 100).objects.map(\.reference))
        #endif
    }

    func close() async throws {
        #if DIRECT_ENGINE_PARITY
        try engine.close()
        #else
        try await core.close()
        #endif
    }

    func recordingOff() throws {
        #if DIRECT_ENGINE_PARITY
        try engine.setRecording(false)
        #else
        try engine.setRecording(.off)
        #endif
    }

    func prune(holding id: UUID) throws -> Int {
        #if DIRECT_ENGINE_PARITY
        try engine.pin(id)
        defer { try? engine.unpin(id) }
        return try engine.prune(keeping: 1)
        #else
        let hold = try engine.holdDetail(from: id, through: id)
        defer { try? engine.releaseHold(hold.id) }
        let boundary = try engine.createCheckpoint(name: "last", state: ParityHost.payload(host.document.value))
        return try engine.consolidateHistory(through: boundary.id, policy: HistoryRetentionPolicy(targetDetailedGroups: 0)).removedGroups
        #endif
    }
}

@main @MainActor private struct StorageParityProbe {
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else { throw ParityError("expected phase and fixture directory") }
        let phase = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        if ["refuse", "refuse-format", "refuse-published", "busy"].contains(phase) {
            do {
                let opened = try await Store(root, create: false, publishedIDs: phase == "refuse-published")
                try await opened.close()
                throw ParityError("Accepted a mismatched document or format")
            } catch let failure as HistoryFailure {
                let expected: HistoryFailureCause = phase == "refuse" ? .identityConflict : (phase == "busy" ? .busy : .compatibility)
                var valid = failure.cause == expected
                #if !DIRECT_ENGINE_PARITY
                // Apple's Core Data reader reports Cocoa 257 for a foreign SQLite catalog.
                if phase == "refuse-format" && failure.cause == .unavailableStore { valid = true }
                #endif
                try requireParity(valid,
                                  "Unexpected admission error: \(failure)")
                print("{\"verified\":true,\"cause\":\"\(failure.cause.rawValue)\"}")
            }
            return
        }
        let create = ["crash-host", "crash-acceptance", "foreign-prune", "seed", "reject", "off", "unknown", "prune", "owner", "off-crash-acceptance", "resource-crash-acceptance", "resource-foreign", "crash-prepared"].contains(phase)
        let blockedLookup = ["suspended","corrupt","recover","traverse","retry-pruned","off-reopen","race-cold","probe-pending"].contains(phase)
        let s: Store
        do {
            s = try await Store(root, create: create, foreign: phase == "foreign-prune" || phase == "resource-foreign",
                                crashStage: phase == "crash-prepared" ? "prepared" : (phase.hasSuffix("crash-acceptance") ? "acceptancePending" : nil), identitiesOnly: blockedLookup,
                                recordingOffFixture: phase.hasPrefix("off"))
        } catch let failure as HistoryFailure where phase == "corrupt" && failure.cause == .corruptHistory {
            print("{\"verified\":true,\"corruptOpenRefused\":true}")
            return
        }
        let h = s.host
        if phase.hasPrefix("resource-") { h.additionalResources = Store.sharedReferences }
        let group = request(10, [4,7])
        switch phase {
        case "crash-prepared","crash-host","crash-acceptance","off-crash-acceptance","resource-crash-acceptance":
            if phase == "off-crash-acceptance" { try s.recordingOff() }
            h.stopAfterDomainCommit = phase == "crash-host"
            _ = await s.engine.submit(group)
            throw ParityError("Did not interrupt the write")
        case "cancelled-preparation":
            try requireParity(!s.suspended && !s.readyToUndo && !s.readyToRedo && (try s.entries()).isEmpty,
                              "Prepared command survived as a usable inverse")
            guard case .failure(let failure) = await s.engine.submit(group), failure.cause == .busy else {
                throw ParityError("Retry redelivered a cancelled preparation")
            }
            try requireParity(h.deliveries == 0 && h.document.receipts.isEmpty && h.lookups == 0, "Prepared operation reached host")
        case "damaged-host-input":
            try requireParity(s.suspended && !s.readyToUndo && !s.readyToRedo && (try s.entries()).isEmpty,
                              "Damaged prepared input was published from host outcome")
            try requireParity(h.document.value == 7 && h.document.receipts.count == 1 && h.deliveries == 0, "Damaged recovery changed host")
        case "suspended","corrupt":
            try requireParity(s.suspended && !s.readyToUndo && !s.readyToRedo && (try s.entries()).isEmpty, "Unsafe suspended group")
            try requireParity(h.deliveries == 0 && h.document.receipts.count <= 1, "Recovery delivered an edit")
            if phase == "corrupt" {
                try requireParity(h.lookups == 0, "Corrupt local evidence was replaced by a host lookup")
                do {
                    let resources = try s.resources()
                    try requireParity(resources.contains(Store.ref(Store.mainScope)), "Corrupt evidence was unprotected")
                } catch let failure as HistoryFailure where failure.cause == .corruptHistory {
                    // A failed retention query authorizes no releases.
                }
                guard case .failure(let failure) = await s.engine.reconcile(), failure.disposition == .suspended else {
                    throw ParityError("Corrupt local evidence reconciled")
                }
            } else { try requireParity(h.lookups > 0, "Missing accepted evidence did not query host outcome") }
        case "recover","recover-from-host","traverse":
            try requireParity(!s.suspended && s.readyToUndo && !s.readyToRedo, "Recovered incorrect position")
            let entries = try s.entries()
            try requireParity(entries.map(\.groupID) == [group.id] && entries.map(\.memberCount) == [2], "Missing recovered group")
            try requireParity(try s.resources().contains(Store.ref(Store.mainScope)), "Lost resource protection")
            let replay = try accepted(await s.engine.submit(group))
            try requireParity(h.document.receipts.count == 1 && replay.token == h.document.receipts[0].token &&
                              replay.groupID == group.id && h.deliveries == 0, "Retry applied the original again")
            try requireParity(phase == "recover-from-host" ? h.lookups > 0 : h.lookups == 0, "Wrong host recovery path")
            if phase == "traverse" { try await traverse(s, group) }
        #if !DIRECT_ENGINE_PARITY
        case "resource-foreign":
            try s.checkResourcePages(count: 2)
            for n in 1...5 { _ = try accepted(await s.engine.submit(request(20+n,[n]))) }
            try s.checkResourcePages(count: 7)
            try requireParity(try s.prune(holding: fixed(21)) == 3, "Wrong foreign pruning count")
            try s.checkResourcePages(count: 4)
            for storeID in [fixed(6), fixed(7)] {
                try requireParity(try s.core.cleanupPending(for: storeID), "Missing cleanup marker")
                do {
                    try await s.core.withRequiredObjects(in: storeID) { _ in throw ParityError("Cleanup escaped unresolved barrier") }
                    throw ParityError("Cleanup ran while a foreign group was pending")
                } catch let error as HistoryFailure { try requireParity(error.cause == .unresolved, "Wrong cleanup failure") }
            }
        #endif
        case "foreign-prune","prune":
            if phase == "foreign-prune" {
                try requireParity(try s.resources().contains(Store.ref(Store.mainScope)), "Foreign scope lost pending resource")
            }
            for n in 1...5 { _ = try accepted(await s.engine.submit(request(20+n,[n]))) }
            try requireParity(try s.prune(holding: fixed(21)) == 3, "Wrong pruning count")
            try requireParity(try Set(s.entries().map(\.groupID)) == [fixed(21),fixed(25)], "Lost protected or current group")
            if phase == "foreign-prune" {
                try requireParity(try s.resources().contains(Store.ref(Store.mainScope)), "Pruning released pending resource")
            }
            try await exactPrunedRetry(s)
        case "retry-pruned":
            try await exactPrunedRetry(s)
        case "owner":
            h.pauseInDelivery = true
            _ = try accepted(await s.engine.submit(group))
            try requireParity(h.deliveries == 1 && h.document.receipts.count == 1, "Unexpected owner delivery count")
        case "seed":
            _ = try accepted(await s.engine.submit(request(50,[1])))
        case "fork":
            _ = try accepted(await s.engine.submit(request(51,[2])))
        case "race":
            let remote = try Data(contentsOf: root.appendingPathComponent("incoming.json"))
            h.replacementBeforeSave = remote
            let result = await s.engine.submit(request(52,[3]))
            guard case .failure(let problem) = result, problem.disposition == .suspended else { throw ParityError("Stale edit succeeded") }
            try requireParity(try Data(contentsOf:h.url) == remote && s.suspended, "Changed replacement document")
        case "race-cold":
            try requireParity(s.suspended && !s.readyToUndo && !s.readyToRedo && h.deliveries == 0 && h.lookups > 0,
                              "Indeterminate stale edit recovered without an authoritative outcome")
            try requireParity(try s.entries().map(\.groupID) == [fixed(50)] && h.document.value == 1,
                              "Indeterminate stale edit became visible")
        case "probe-pending":
            let visible = try s.entries().map(\.groupID)
            let observed = !s.suspended || s.readyToUndo || !visible.isEmpty
            let report: [String: Any] = ["verified":true, "safeRefusal":!observed && h.deliveries == 0 && h.lookups == 0,
                "canUndo":s.readyToUndo, "suspended":s.suspended,"visibleGroups":visible.map(\.uuidString),
                "value":h.document.value,"hostDeliveries":h.deliveries,"outcomeLookups":h.lookups]
            try await s.close()
            print(String(decoding: try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys]),as:UTF8.self))
            return
        case "probe-damaged-undo":
            let before = try Data(contentsOf: h.url)
            let result = await s.engine.undo()
            let after = try Data(contentsOf: h.url)
            let refused: Bool
            if case .failure = result { refused = true } else { refused = false }
            let report: [String: Any] = ["verified":true, "safeRefusal":refused && before == after && h.deliveries == 0,
                "result":String(describing:result), "value":h.document.value, "hostDeliveries":h.deliveries,
                "receipts":h.document.receipts.count]
            try await s.close()
            print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys]),as:UTF8.self))
            return
        case "off":
            try s.recordingOff()
            _ = try accepted(await s.engine.submit(group))
            try requireParity(s.readyToUndo && (try s.entries()).isEmpty, "Incorrect recording-off session history")
        case "off-reopen":
            try requireParity(!s.readyToUndo && !s.readyToRedo && (try s.entries()).isEmpty, "Recording-off history survived reopen")
            let replay = try accepted(await s.engine.submit(group))
            try requireParity(replay.token == h.document.receipts.first?.token && h.deliveries == 0 && h.lookups == 0, "Recording-off retry redelivered")
        case "reject":
            h.rejectNext = true
            try requireParity(await s.engine.submit(request(11,[19])) == .rejected, "Rejected edit got accepted")
            _ = try accepted(await s.engine.submit(group))
            h.rejectNext = true
            try requireParity(await s.engine.undo() == .rejected, "Rejected grouped inverse got accepted")
            try requireParity(!s.readyToUndo && !s.readyToRedo && h.document.value == 7, "Rejected inverse changed eligibility improperly")
        case "reject-reopen":
            try requireParity(!s.readyToUndo && !s.readyToRedo && (try s.entries()).map(\.groupID) == [group.id], "Rejected inverse position was lost")
            try requireParity(await s.engine.submit(request(11,[19])) == .rejected && h.deliveries == 0, "Rejected retry redelivered")
        case "unknown":
            h.hideNextResponse = true
            guard case .failure(let problem) = await s.engine.submit(group), problem.disposition == .suspended else { throw ParityError("Unknown result published") }
            try requireParity((try s.entries()).isEmpty && h.document.value == 7, "Unknown group visible")
        default: throw ParityError("unknown phase "+phase)
        }
        let status:[String:Any] = ["verified":true,"phase":phase,"value":h.document.value,"receipts":h.document.receipts.count,
            "outcomeLookups":h.lookups,"hostDeliveries":h.deliveries,"canUndo":s.readyToUndo,"canRedo":s.readyToRedo,"suspended":s.suspended]
        try await s.close()
        print(String(decoding:try JSONSerialization.data(withJSONObject:status,options:[.sortedKeys]),as:UTF8.self))
    }

    static func traverse(_ store: Store, _ group: HistoryCommand) async throws {
        let h = store.host
        let undo = try accepted(await store.engine.undo())
        let reversed = h.document.receipts.last!
        try requireParity(reversed.token == undo.token && reversed.members.map(\.id) == Array(group.members.map(\.id).reversed()) &&
                          reversed.members.map(\.after) == [4,0] && h.document.value == 0, "Partial or out-of-order Undo")
        let redo = try accepted(await store.engine.redo())
        let forward = h.document.receipts.last!
        try requireParity(forward.token == redo.token && forward.members.map(\.id) == group.members.map(\.id) &&
                          forward.members.map(\.after) == [4,7] && h.document.value == 7 && h.deliveries == 2, "Wrong Redo")
    }

    static func exactPrunedRetry(_ store: Store) async throws {
        let before = store.host.deliveries
        let command = request(23,[3])
        let replay = try accepted(await store.engine.submit(command))
        try requireParity(replay.token == store.host.document.receipts.first(where:{$0.command==command.id})?.token &&
                          replay.groupID == command.id && store.host.deliveries == before, "Pruned receipt changed")
        let conflict = await store.engine.submit(request(23,[93]))
        guard case .failure = conflict else { throw ParityError("Reused ID accepted different content") }
        try requireParity(store.host.deliveries == before, "Conflicting retry reached host")
    }
}
