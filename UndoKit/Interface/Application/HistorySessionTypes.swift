// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Host-selected placement and identities for framework-owned history and draft journals.
public struct HistorySessionConfiguration: Sendable {
    /// Canonical local file URL of the physical history store. Multiple scopes can share it.
    public let historyURL: URL
    /// Stable host-defined History Scope identity, shared by its editing contexts.
    public let scope: UUID
    /// Stable identity of the working store. Preserve it across moves and assign a new one to an independent copy.
    public let workingIdentity: UUID
    /// Physical store open mode, which must match the mode used to open the host lease.
    public let mode: HistoryOpenMode
    /// Whether to create or reopen the scope inside the physical store.
    public let scopeMode: HistoryScopeOpenMode
    /// Admission and capacity limits. All scopes sharing this store must agree on the limits.
    public let limits: HistoryLimits
    /// Canonical root for draft journals. UndoKit appends the working identity and scope.
    public let journalDirectory: URL

    /// Configures one working History Scope without opening its files.
    ///
    /// If `scopeMode` is nil, a new store creates its scope and an existing or
    /// independent-copy store reopens its scope. Specify a scope mode explicitly
    /// to create a new scope in an existing store.
    /// If `journalDirectory` is nil, UndoKit uses a sibling `HistoryDrafts` directory.
    public init(
        historyURL: URL, scope: UUID, workingIdentity: UUID,
        mode: HistoryOpenMode, scopeMode: HistoryScopeOpenMode? = nil,
        limits: HistoryLimits = HistoryLimits(),
        journalDirectory: URL? = nil
    ) {
        self.historyURL = historyURL.standardizedFileURL.resolvingSymlinksInPath()
        self.scope = scope
        self.workingIdentity = workingIdentity
        self.mode = mode
        if let scopeMode {
            self.scopeMode = scopeMode
        } else {
            switch mode {
            case .create: self.scopeMode = .create
            case .existing, .independentCopy: self.scopeMode = .existing
            }
        }
        self.limits = limits
        self.journalDirectory =
            (journalDirectory
            ?? self.historyURL.deletingLastPathComponent()
            .appendingPathComponent("HistoryDrafts", isDirectory: true)).standardizedFileURL.resolvingSymlinksInPath()
    }
}

/// Acquires and releases the host-owned domain resources for a History Session.
///
/// Create the lease without acquiring domain resources. The collection retains it
/// before calling `open(_:)` and owns the framework's history-store lifecycle.
/// Lease callbacks must return before the application requests closure of the same
/// session. They may be called as part of recovery from partial acquisition.
@MainActor public protocol HistoryHostLease: AnyObject {
    /// Acquire the corresponding host state. Require existing host state when
    /// reopening or adopting a copy, and refuse existing host state when creating.
    func open(_ mode: HistoryOpenMode) async throws
    /// Releases domain ownership after UndoKit has closed the session's history resources.
    /// Handle partial acquisition if opening failed and allow a retry if closure throws.
    func close() async throws
}

/// Store configuration and host operation registrations returned during session opening.
public struct HistorySessionSetup: Sendable {
    /// Placement, identities and opening policy for the requested scope.
    public let configuration: HistorySessionConfiguration
    /// The scope's operation declarations, with one registration per unique family name.
    public let operations: [AnyHistoryOperation]
    /// Whole-group delivery for work that spans operation families.
    public let atomicGroupExecutor: HistoryHostRegistry.AtomicGroupExecutor?
    /// Authoritative token lookup for the same mixed-family groups, without reapplying them.
    public let atomicOutcomeLookup: HistoryHostRegistry.AtomicOutcomeLookup?
    /// On reopen, return the authoritative accepted tokens for this scope in the document's
    /// active generation. Return nil only for a pristine document that has never bound a
    /// generation. Throw if the generation differs or evidence is unavailable. A mismatch
    /// blocks recovery and editing.
    public let acceptedTokens: (@Sendable (_ generation: UUID) throws -> Set<HistoryToken>?)?
    /// Binds the scope's host configuration and at least one operation declaration.
    ///
    /// Supply both mixed-family callbacks together or omit both for single-family
    /// groups. The host must commit each accepted effect atomically with its receipt.
    /// Supply `acceptedTokens` to validate document and history continuity on reopen.
    public init(
        configuration: HistorySessionConfiguration, operations: [AnyHistoryOperation],
        atomicGroupExecutor: HistoryHostRegistry.AtomicGroupExecutor? = nil,
        atomicOutcomeLookup: HistoryHostRegistry.AtomicOutcomeLookup? = nil,
        acceptedTokens: (@Sendable (UUID) throws -> Set<HistoryToken>?)? = nil
    ) {
        self.configuration = configuration
        self.operations = operations
        self.atomicGroupExecutor = atomicGroupExecutor
        self.atomicOutcomeLookup = atomicOutcomeLookup
        self.acceptedTokens = acceptedTokens
    }
}

/// Lifecycle and recovery state of a History Session. Inspect
/// ``HistorySessionStatus/isEditingBlocked`` for the combined editing gate.
public enum HistorySessionPhase: Equatable, Sendable {
    /// Phases of opening, editing, recovery and closure.
    ///
    /// - `opening` acquires the host lease, opens history and examines recovery evidence.
    /// - `ready` is open and idle. A retained draft can still require a decision.
    /// - `busy` has queued, executing or reconciling history work.
    /// - `suspended` has unresolved history work or a persistence problem that gates ordinary editing.
    /// - `closing` has stopped accepting new work and is attempting to release ownership.
    /// - `closed` has released the session's history resources and host lease.
    /// - `blocked` has an opening, presentation or closure issue. Inspect the session's issue.
    case opening, ready, busy, suspended, closing, closed, blocked
}

/// Presentation readiness and Undo/Redo Availability for a History Session.
///
/// Use this status for document controls. For a focused editor’s native menu,
/// consult the UndoManager that will handle the action. The transaction snapshot
/// omits native editing and draft decisions.
///
/// ## Topics
///
/// ### Drive document controls
///
/// - ``isEditingBlocked``
/// - ``canUndo``
/// - ``canRedo``
///
/// ### Explain interrupted editing
///
/// - ``phase``
/// - ``issue``
/// - ``requiresDraftDecision``
public struct HistorySessionStatus: Equatable, Sendable {
    /// Current lifecycle and recovery phase.
    public let phase: HistorySessionPhase
    /// Whether the session currently offers Undo, including live native edits.
    public let canUndo: Bool
    /// Whether the session currently offers Redo, including live native edits.
    public let canRedo: Bool
    /// A recorded opening, closing or native editing failure, if present.
    public let issue: HistoryFailure?
    /// Whether a retained or rejected draft must be addressed before ordinary editing can proceed.
    public let requiresDraftDecision: Bool
    /// Whether ordinary editing is gated by the current phase or a draft decision.
    /// A native integration may still allow an existing composition or rejected draft to be edited.
    public var isEditingBlocked: Bool { phase != .ready || requiresDraftDecision }
    /// Creates a status value from the observed lifecycle, availability and draft state.
    public init(
        phase: HistorySessionPhase, canUndo: Bool, canRedo: Bool,
        issue: HistoryFailure?, requiresDraftDecision: Bool
    ) {
        self.phase = phase
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.issue = issue
        self.requiresDraftDecision = requiresDraftDecision
    }
}

/// Delivery certainty is explicit: unexecuted requests must be submitted as fresh intent.
///
/// ## Topics
///
/// ### Update the presentation
///
/// - ``accepted(_:)``
/// - ``noChange``
///
/// ### Handle refusal or non-delivery
///
/// - ``rejected``
/// - ``unexecuted(_:)``
///
/// ### Inspect a failure or reconcile
///
/// - ``failed(_:)``
/// - ``unresolved(_:)``
public enum HistorySubmissionResult: Equatable, Sendable {
    /// The host accepted the operation and UndoKit finalized it. Check session status for editing readiness.
    case accepted(HistoryReceipt)
    /// Nothing required delivery, or a draft was discarded locally.
    case noChange
    /// The host authoritatively refused a delivered Command.
    case rejected
    /// This request never reached host delivery. After addressing the failure,
    /// submit any still-needed change as fresh intent.
    case unexecuted(HistoryFailure)
    /// Delivery completed with a proved usable failure, without unresolved host effects.
    case failed(HistoryFailure)
    /// Prepared or delivered work still requires authoritative recovery or finalization.
    case unresolved(HistoryFailure)

    init(_ result: HistoryResult) {
        switch result {
        case .accepted(let receipt): self = .accepted(receipt)
        case .noChange: self = .noChange
        case .rejected: self = .rejected
        case .failure(let failure):
            if failure.stage == .admission || failure.stage == .preparation {
                self = .unexecuted(failure)
            } else if failure.disposition != .usable {
                self = .unresolved(failure)
            } else {
                self = .failed(failure)
            }
        }
    }
}

/// A point-in-time summary of an owner retained by a ``HistorySessions`` collection.
public struct HistorySessionEntry: Sendable {
    /// Canonical document URL under which the owner was opened.
    public let documentURL: URL
    /// The owner's status when this entry was read.
    public let status: HistorySessionStatus
    /// Number of connected presentations, independent of whether the owner is ready.
    public let attachmentCount: Int
}

/// Optional host metadata derived once from a family's typed intent.
public struct HistoryOperationMetadata: Sendable {
    /// Host-authored historical origin of a restoration Command, if any.
    public let restorationOrigin: UUID?
    /// Optional opaque group display data, limited to 4 KiB of encoded bytes.
    public let presentation: HistoryPayload?
    /// Supplies optional restoration provenance and display data for the complete group.
    public init(restorationOrigin: UUID? = nil, presentation: HistoryPayload? = nil) {
        self.restorationOrigin = restorationOrigin
        self.presentation = presentation
    }
}
