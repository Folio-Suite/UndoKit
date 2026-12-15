// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Read, maintain or recover history using the document’s existing session.
///
/// Access this through ``HistorySession/advanced``. The handle holds a weak reference
/// to its session. Keep the document owner alive while you use it. You can inspect
/// history on a blocked session with an open engine. Creating a Recovery Plan,
/// creating a Checkpoint, changing holds, consolidating history or changing recording
/// requires a ready, idle session. Settle native editing and resolve draft decisions first.
/// See <doc:RetainedHistoryAndResources> for the lifetime of holds and recovery plans.
///
/// ## Topics
///
/// ### Browse history
///
/// - ``readIdentity()``
/// - ``historyPage(after:limit:)``
/// - ``presentation(forGroup:)``
/// - ``nativeActionNames(resolve:)``
///
/// ### Manage checkpoints and holds
///
/// - ``checkpoints(after:limit:)``
/// - ``checkpoint(id:)``
/// - ``createCheckpoint(id:name:state:resources:)``
/// - ``holdState(_:id:)``
/// - ``holdDetail(from:through:id:)``
/// - ``retentionHolds()``
/// - ``releaseHold(_:)``
/// - ``consolidateHistory(through:policy:)``
///
/// ### Reconstruct a past state
///
/// - ``beginRecoveryPlan(from:to:using:)``
/// - ``recoveryCheckpoint(_:)``
/// - ``recoveryPage(_:after:limit:)``
/// - ``recoveryMaterial(_:groupID:ordinal:)``
/// - ``releaseRecoveryPlan(_:)``
/// - ``cancelRecoveryPlan(_:)``
///
/// ### Coordinate resources and copies
///
/// - ``requiredObjects(in:after:limit:)``
/// - ``withRequiredObjects(in:cleanup:)``
/// - ``withCoordinatedCopy(to:capture:)``
/// - ``withSynchronousCoordinatedCopy(to:capture:)``
///
/// ### Submit encoded commands and control recording
///
/// - ``submit(_:)``
/// - ``recordingMode()``
/// - ``setRecording(_:baseline:resources:)``
///
/// ### Replace a history generation
///
/// - ``clearHistory(adopting:resources:)``
/// - ``resetUnresolvedHistory(adopting:resources:quarantineAt:)``
@MainActor public final class HistorySessionAdvanced: HistoryReading, HistoryRetentionManaging {
    weak var session: HistorySession?
    init(session: HistorySession) { self.session = session }
    // Even a synchronous mutation can retire material a draft still needs. Reads may inspect
    // a blocked scope, but a maintenance write must also pass the native and transaction
    // admission checks.
    private func engine(mutating: Bool = false) throws -> HistoryEngine {
        guard let session, let engine = session.engine, session.status.phase != .closed,
            session.status.phase != .closing
        else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        if mutating {
            guard session.status.phase == .ready, !session.status.requiresDraftDecision,
                try session.nativeCoordinator.capturePrerequisite() == nil
            else {
                throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
            }
            try engine.transaction.requireIdle()
        }
        return engine
    }
    /// Submits an already encoded Command through the session’s transaction queue.
    ///
    /// Preserve the original identity and fingerprint when retrying the same intent. An
    /// unresolved result requires reconciliation with the host before further edits. Use a
    /// typed command handle when the host registered a typed operation.
    public func submit(_ command: HistoryCommand) async -> HistorySubmissionResult {
        do { return HistorySubmissionResult(await (try engine()).submit(command)) } catch {
            return .unexecuted(HistorySession.describe(error, stage: .admission))
        }
    }
    public func checkpoint(id: UUID) throws -> HistoryCheckpoint? { try engine().checkpoint(id: id) }
    public func checkpoints(after sequence: Int64? = nil, limit: Int) throws -> [HistoryCheckpointInfo] {
        try engine().checkpoints(after: sequence, limit: limit)
    }
    public func historyPage(after sequence: Int64? = nil, limit: Int) throws -> [HistoryEntry] {
        try engine().historyPage(after: sequence, limit: limit)
    }
    /// Reads the committed tree independently of any live field editing.
    public func branchPage(_ query: HistoryBranchQuery, after cursor: HistoryBranchCursor?,
                           limit: Int) throws -> HistoryBranchPage {
        try engine().branchPage(query, after: cursor, limit: limit)
    }
    public func readIdentity() throws -> HistoryReadIdentity { try engine().readIdentity() }
    public func presentation(forGroup id: UUID) throws -> HistoryPayload? { try engine().presentation(forGroup: id) }
    public func nativeActionNames(resolve: (HistoryPayload) throws -> String?) throws -> (
        snapshot: HistorySnapshot, names: HistoryNativeActionNames
    ) {
        try engine().nativeActionNames(resolve: resolve)
    }
    /// Protects a fixed path through retained history for the host to reconstruct.
    ///
    /// Start on a ready, idle session after settling native editing and resolving draft
    /// decisions. For a current source, capture coherent domain state first. Supply
    /// evidence that accepted effects reproduce the transitions along the path.
    /// - Returns: A session-bound plan. Release it on success, failure or abandonment.
    /// - Throws: A failure if the session is busy or suspended, the target or path is
    ///   unavailable, the plan limit is reached or the task is cancelled.
    public func beginRecoveryPlan(
        from source: HistoryRecoverySource, to target: HistoryRecoveryTarget,
        using evidence: HistoryReconstructionEvidence
    ) throws -> HistoryRecoveryPlan {
        try engine(mutating: true).beginRecoveryPlan(from: source, to: target, using: evidence)
    }
    public func recoveryPage(_ plan: HistoryRecoveryPlan, after cursor: Int64? = nil, limit: Int) throws
        -> HistoryRecoveryPage {
        try engine().recoveryPage(plan, after: cursor, limit: limit)
    }
    public func recoveryMaterial(_ plan: HistoryRecoveryPlan, groupID: UUID, ordinal: Int) throws
        -> HistoryRecoveryMaterial {
        try engine().recoveryMaterial(plan, groupID: groupID, ordinal: ordinal)
    }
    public func recoveryCheckpoint(_ plan: HistoryRecoveryPlan) throws -> HistoryCheckpoint? {
        try engine().recoveryCheckpoint(plan)
    }
    public func releaseRecoveryPlan(_ plan: HistoryRecoveryPlan) { session?.engine?.releaseRecoveryPlan(plan) }
    public func cancelRecoveryPlan(_ plan: HistoryRecoveryPlan) { session?.engine?.cancelRecoveryPlan(plan) }
    public func createCheckpoint(
        id: UUID, name: String?, state: HistoryPayload,
        resources: [HistoryObjectReference]
    ) throws -> HistoryCheckpointInfo {
        try engine(mutating: true).createCheckpoint(id: id, name: name, state: state, resources: resources)
    }
    public func holdState(_ checkpointID: UUID, id: UUID) throws -> HistoryRetentionHold {
        try engine(mutating: true).holdState(checkpointID, id: id)
    }
    public func holdDetail(
        from firstGroupID: UUID, through lastGroupID: UUID, id: UUID
    ) throws -> HistoryRetentionHold {
        try engine(mutating: true).holdDetail(from: firstGroupID, through: lastGroupID, id: id)
    }
    public func releaseHold(_ id: UUID) throws { try engine(mutating: true).releaseHold(id) }
    public func retentionHolds() throws -> [HistoryRetentionHold] { try engine().retentionHolds() }
    public func consolidateHistory(through checkpointID: UUID, policy: HistoryRetentionPolicy) throws
        -> HistoryConsolidationResult {
        try engine(mutating: true).consolidateHistory(through: checkpointID, policy: policy)
    }
    /// Reads this scope’s persisted recording policy.
    /// - Throws: A failure if the session has no usable engine or the store cannot be read.
    public func recordingMode() throws -> HistoryRecordingMode { try engine().recordingMode() }
    /// Changes how the scope retains new edits at a settled boundary.
    ///
    /// With recording off, an accepted edit opens a gap in durable Undo. Its inverse remains
    /// available in the current session. Turning recording back on requires a coherent host
    /// baseline and the resources needed to interpret it.
    /// - Returns: The new checkpoint ID when re-enabling recording, or nil when switching
    ///   off or requesting the current mode.
    /// - Throws: A failure for a busy scope, active recovery plan, invalid baseline or
    ///   storage error.
    @discardableResult public func setRecording(
        _ mode: HistoryRecordingMode, baseline: HistoryPayload? = nil,
        resources: [HistoryObjectReference] = []
    ) throws -> UUID? {
        try engine(mutating: true).setRecording(mode, baseline: baseline, resources: resources)
    }
    /// Starts a new generation from the host’s current state, discarding this scope’s
    /// history, checkpoints and holds.
    ///
    /// Settle drafts and transactions first. Supply the resources needed by the new
    /// baseline. After success, reattach native editors and obtain new command handles.
    /// Other scopes and the host’s own data are independent of this reset.
    /// - Returns: The new generation ID.
    /// - Throws: A failure if the session cannot retire the generation, store the baseline
    ///   or release native state.
    @discardableResult public func clearHistory(
        adopting baseline: HistoryPayload,
        resources: [HistoryObjectReference] = []
    ) throws -> UUID {
        let generation = try engine(mutating: true).clearHistory(adopting: baseline, resources: resources)
        try session?.retireGeneration()
        return generation
    }
    /// Abandons an irrecoverable outcome after preserving a copy of the entire history
    /// store.
    ///
    /// Use this only when reconciliation cannot establish the outcome. First determine the
    /// current document state independently. Supply that state as the baseline, its required
    /// resources and a new quarantine URL. The copy can remain there even if a later step
    /// fails.
    /// - Returns: The new generation ID. Reattach editors and reacquire command handles.
    /// - Throws: A failure if the scope lacks a suspended pending transaction, a draft or
    ///   recovery plan intervenes, or copying or resetting fails.
    @discardableResult public func resetUnresolvedHistory(
        adopting baseline: HistoryPayload,
        resources: [HistoryObjectReference] = [], quarantineAt destination: URL
    ) throws -> UUID {
        guard let session, try session.nativeCoordinator.capturePrerequisite() == nil else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        let generation = try engine().resetUnresolvedHistory(
            adopting: baseline, resources: resources, quarantineAt: destination)
        try session.retireGeneration()
        return generation
    }
    /// Lists distinct objects required by any scope in this physical store for the given
    /// retention store.
    ///
    /// Start with a nil cursor and pass each page’s next cursor to continue. Separate calls
    /// can observe different commits. For deletion decisions, read the pages inside
    /// ``withRequiredObjects(in:cleanup:)``.
    /// - Throws: A failure for a limit outside `1...maxReadPage`, a cursor from another
    ///   retention store, an explicitly empty version key or an unavailable session or store.
    public func requiredObjects(
        in retentionStore: UUID, after cursor: HistoryObjectReference? = nil,
        limit: Int
    ) throws -> HistoryRequiredObjectPage {
        try engine().store.requiredObjects(in: retentionStore, after: cursor, limit: limit)
    }
    /// Holds other history mutations across the store while the host cleans up its
    /// resources.
    ///
    /// Every attached scope must be ready with native editing settled and draft decisions
    /// resolved. Cancellation while waiting for the store to become idle stops cleanup.
    ///
    /// Page through ``requiredObjects(in:after:limit:)`` inside the callback. Account for
    /// objects the document itself needs and commit the cleanup atomically in the host.
    /// Allow retries if a later save fails. Avoid history mutations, closure and nested
    /// maintenance until the callback returns.
    /// - Throws: A session or store failure, or an error from the cleanup callback.
    public func withRequiredObjects(
        in retentionStore: UUID,
        cleanup: @MainActor (HistorySessionAdvanced) async throws -> Void
    ) async throws {
        let engine = try engine(mutating: true)
        try session?.storeOwner?.requireNativeIdle()
        try await engine.store.withRequiredObjects(in: retentionStore) { _ in try await cleanup(self) }
    }
    /// Stages matching host data and a closed history file in a synchronous package writer.
    ///
    /// First settle editing asynchronously. Every scope in this store must be open and ready
    /// with no live edit, draft decision, admission, recovery or maintenance in progress.
    /// This method never waits for other work. The callback and full store copy perform
    /// synchronous I/O on the main actor. Prefer ``withCoordinatedCopy(to:capture:)`` when
    /// the host needs to suspend or prepare a snapshot before entering the writer.
    ///
    /// - Parameters:
    ///   - destination: An unused history file URL in an exclusively coordinated staging package.
    ///   - capture: Writes matching document data, receipts and resources for all scopes while
    ///     history mutations are refused. The supplied history URL is reserved for UndoKit.
    ///     UndoKit writes history there only after this closure returns successfully.
    /// - Throws: A session, admission, storage or host error. Cancellation is checked before
    ///   capture. The host controls any later cancellation. Publish only on successful return.
    ///   On any error discard the entire staging package before retrying. Keep the source intact.
    public func withSynchronousCoordinatedCopy(
        to destination: URL, capture: @MainActor (URL) throws -> Void
    ) throws {
        guard let owner = session?.storeOwner else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        try owner.requireNativeIdle()
        try engine(mutating: true).store.captureIdleCopy(to: destination) { url in
            try capture(url)
            // A native Undo registration can block a sibling synchronously during the write.
            try owner.requireNativeIdle()
        }
    }

    /// Captures a closed history copy and matching host state at one boundary.
    ///
    /// Choose an unused destination. Every attached scope must be ready with native
    /// editing settled and draft decisions resolved. Cancellation while waiting for
    /// the store to become idle stops the copy.
    ///
    /// UndoKit pauses admissions across the store while the callback captures the
    /// corresponding document and resources. The host owns cancellation during capture.
    /// Avoid history mutations, closure and nested maintenance until the callback returns.
    /// - Throws: A failure if the store cannot be copied, or the callback’s error. A
    ///   completed history copy remains at the destination if capture throws. Keep it separate
    ///   from usable document copies.
    public func withCoordinatedCopy(
        to destination: URL,
        capture: @MainActor (URL) async throws -> Void
    ) async throws {
        let engine = try engine(mutating: true)
        try session?.storeOwner?.requireNativeIdle()
        try await engine.store.withCoordinatedCopy(to: destination, capture: capture)
    }
}
