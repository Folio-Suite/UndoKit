// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// Result from a typed host operation. Rejection must prove no semantic effect.
public enum HistoryTypedOutcome<Effect> {
    /// Every member took effect atomically. Return durable evidence in delivery member order.
    case accepted([HistoryTypedEffect<Effect>])
    /// Authoritative proof that no member changed domain state.
    case rejected
    /// The host cannot prove acceptance or no-effect; preserve evidence for outcome lookup.
    case unresolved
}

/// Actor-local accepted evidence encoded by the registered effect codec.
/// The handler must reconstruct this evidence from its durable receipt after interruption.
public struct HistoryTypedEffect<Effect> {
    /// Delivered member identity to which this accepted evidence belongs.
    public let memberID: UUID
    /// Typed compensation input owned and interpreted by the handler.
    public let undo: Effect
    /// Typed reapplication input owned and interpreted by the handler.
    public let redo: Effect
    /// Opaque dependencies secured by the host before reporting acceptance.
    public let resources: [HistoryObjectReference]

    /// Supplies typed compensation and reapplication evidence for one member.
    /// Values stay on the handler's actor until encoded for durable history.
    /// - Parameters:
    ///   - memberID: Accepted member this evidence belongs to.
    ///   - undo: Value interpreted by the host's Undo callback.
    ///   - redo: Value interpreted by the host's Redo callback.
    ///   - resources: Objects and versions required to interpret this accepted effect.
    public init(
        memberID: UUID, undo: Effect, redo: Effect,
        resources: [HistoryObjectReference] = []
    ) {
        self.memberID = memberID
        self.undo = undo
        self.redo = redo
        self.resources = resources
    }
}

// MARK: - Handler contracts

/// Structural metadata accompanying a whole-group typed host callback.
/// The token binds durable outcome evidence; the host interprets restoration provenance.
public struct HistoryOperationContext: Sendable {
    /// Bind this token to the host's durable receipt in the same atomic domain change.
    public let token: HistoryToken
    /// The host-authored historical origin of a restoration Command, when supplied.
    public let restorationOrigin: UUID?

    /// Packages engine delivery metadata for a typed host callback; it does not authorize effects.
    public init(token: HistoryToken, restorationOrigin: UUID? = nil) {
        self.token = token
        self.restorationOrigin = restorationOrigin
    }
}

/// Common typed values for an operation handler. Values need not be `Sendable`.
public protocol HistoryTypedOperationHandler: AnyObject, Sendable {
    /// Host-owned intent decoded on the handler’s actor before ordinary execution.
    associatedtype Command
    /// Host-owned compensation and reapplication evidence, distinct from intent if necessary.
    associatedtype Effect
}

/// An actor that owns one operation family's domain values and acceptance rules.
///
/// Delivery and effect codecs run on this actor. For every accepted Command,
/// Undo or Redo, commit the context token and evidence atomically with the
/// domain change. Return one effect per delivered member in delivery order.
/// Return unresolved if the evidence establishes neither acceptance nor rejection.
/// Awaiting another operation on this History Scope from its own callback is
/// subject to the session's reentry guard.
///
/// ## Topics
///
/// ### Apply one complete group
///
/// - ``apply(_:context:)``
/// - ``undo(_:context:)``
/// - ``redo(_:context:)``
///
/// ### Look up a delivered operation
///
/// - ``outcome(for:)``
///
/// ### Submit through a typed handle
///
/// - ``submit(_:using:)``
/// - ``submitGroup(_:using:)``
public protocol HistoryOperationHandler: Actor, HistoryTypedOperationHandler {
    /// Applies all commands atomically or proves that none took effect.
    func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reverses the entire group atomically or proves that none took effect.
    func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reapplies the entire group atomically or proves that none took effect.
    func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reads durable evidence without applying a Command again; absence is unresolved.
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect>
}

/// A main-actor variant for Cocoa document models and other main-actor-owned data.
///
/// The same atomic delivery, ordered effect and durable receipt requirements
/// apply as for ``HistoryOperationHandler``. Keep actor-local domain values
/// on the main actor and return unresolved when authoritative evidence is unavailable.
///
/// ## Topics
///
/// ### Apply one complete group
///
/// - ``apply(_:context:)``
/// - ``undo(_:context:)``
/// - ``redo(_:context:)``
///
/// ### Look up a delivered operation
///
/// - ``outcome(for:)``
///
/// ### Submit through a typed handle
///
/// - ``submit(_:using:)``
/// - ``submitGroup(_:using:)``
@MainActor public protocol MainActorHistoryOperationHandler: AnyObject, HistoryTypedOperationHandler {
    /// Applies all commands atomically and persists the context token with the outcome.
    func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reverses the whole group atomically or proves that none took effect.
    func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reapplies the whole group atomically or proves that none took effect.
    func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect>
    /// Reads durable evidence without applying a Command again; absence is unresolved.
    func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect>
}
