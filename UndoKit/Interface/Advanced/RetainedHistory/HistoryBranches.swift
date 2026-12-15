// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// A location in the logical history of one scope.
public enum HistoryBranchLink: Equatable, Sendable {
    /// Before the first edit of this generation.
    case root
    /// An original Undo Group, even if it has since lost ordinary Redo eligibility.
    case group(UUID)
    /// Recording stopped and the document moved beyond the last recorded state.
    case recordingBoundary
    /// Retained evidence cannot prove the relationship.
    case unavailable
}

/// The logical position and ordinary eligibility observed together.
public struct HistoryBranchPosition: Equatable, Sendable {
    /// The last accepted transition can itself be an Undo or Redo.
    public let identity: HistoryReadIdentity
    /// Where the author is on the logical path after that transition.
    public let current: HistoryBranchLink
    /// Eligible group for ordinary Undo, including a possible session-only group.
    public let nextUndo: UUID?
    /// Eligible group for ordinary Redo, including a possible session-only group.
    public let nextRedo: UUID?
}

/// A structural query. Only original Commands form nodes in the tree.
public enum HistoryBranchQuery: Equatable, Sendable {
    /// Follow parents from a group (inclusive), or from the active position for nil.
    case ancestry(from: UUID?)
    /// Direct continuations of an original Command in creation order. With nil, return
    /// Commands without a recorded parent key. Inspect each parent before assuming a root.
    case children(parent: UUID?)
    /// Leaves of the known retained links, newest first. Filters a bounded window of
    /// Commands, so even an empty page may have a continuation.
    case tips
    /// Metadata and logical associations for checkpoints in sequence order.
    case checkpoints
    /// Known missing accepted transitions in sequence order, including unrecorded edits.
    case gaps
}

/// Structural availability for a reverse Recovery Plan from the current domain state.
/// This does not reserve a plan or verify payload bytes, host codecs or resources.
public enum HistoryBranchRecovery: Equatable, Sendable {
    /// No known gap blocks a plan from the current position.
    case fromCurrent
    /// An accepted transition on the route was retired.
    case gap
    /// Recording is off or the route crosses a recording boundary.
    case recordingBoundary
}

/// An original Undo Group. Restoration provenance belongs to the entry, separate from its parent.
public struct HistoryBranchNode: Equatable, Sendable {
    /// Metadata for this Command in the acceptance chronology.
    public let entry: HistoryEntry
    /// The logical position immediately before the Command.
    public let parent: HistoryBranchLink
    /// Whether the retained structure supports reverse reconstruction.
    public let recovery: HistoryBranchRecovery
}

/// A checkpoint and its location after accounting for compensation and reapplication.
public struct HistoryBranchCheckpoint: Equatable, Sendable {
    /// Lightweight host metadata. Fetch state separately by ID.
    public let info: HistoryCheckpointInfo
    /// The author's position when the checkpoint was created, if still known.
    public let position: HistoryBranchLink
}

/// An opaque continuation bound to this reader, query and observed position.
public struct HistoryBranchCursor: Equatable, Sendable {
    let reader: UUID
    let position: HistoryBranchPosition
    let query: HistoryBranchQuery
    let sequence: Int64
}

/// A bounded structural read. No effect is decoded or delivered.
public struct HistoryBranchPage: Equatable, Sendable {
    /// Compare positions before combining results from different queries.
    public let position: HistoryBranchPosition
    /// The resolved start of an ancestry query, even if there are no nodes. Nil for other queries.
    public let ancestryStart: HistoryBranchLink?
    /// Logical groups matching the query in traversal order.
    public let nodes: [HistoryBranchNode]
    /// Only populated for a checkpoint query.
    public let checkpoints: [HistoryBranchCheckpoint]
    /// Inclusive intervals from the gap records, only populated for a gap query.
    public let gaps: [ClosedRange<Int64>]
    /// Continue the same query until this becomes nil.
    public let nextCursor: HistoryBranchCursor?
}
