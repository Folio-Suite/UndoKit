// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

/// A typed capability tied to this session epoch, generation and registered handler.
///
/// Get the handle from ``HistorySession/commands(for:)``. Reacquire it after
/// reopening the session or retiring its History Generation.
public struct HistoryCommands<Command: Sendable>: Sendable {
    let session: HistorySession
    let operation: HistoryOperation<Command>
    let epoch: UUID
    let generation: UUID

    // MARK: - Submit typed intent

    /// Submits one semantic Command through the session's bounded admission queue.
    ///
    /// Supply a capture callback in the operation declaration if a Command refers
    /// to mutable values. Capture runs before asynchronous encoding can start.
    @MainActor public func submit(_ command: Command) async -> HistorySubmissionResult {
        await submitGroup([command])
    }

    /// Submits a nonempty ordered group to one host callback for atomic execution.
    ///
    /// UndoKit reserves admission order before async encoding and settles any
    /// prerequisite native draft before delivery. Cancellation can remove work
    /// still waiting. Work that may have reached the host keeps its recovery
    /// evidence and can return ``HistorySubmissionResult/unresolved(_:)``.
    @MainActor public func submitGroup(_ commands: [Command]) async -> HistorySubmissionResult {
        await session.submit(commands, using: self)
    }

    // MARK: - Controlled failure evidence

    #if DEBUG
    /// Submits a group with a history finalization failure injected after host acceptance.
    @MainActor public func submitGroupWithInjectedFinalizationFailure(_ commands: [Command]) async
        -> HistorySubmissionResult {
        await session.submit(commands, using: self, injectFinalizationFailure: true)
    }
    /// Submits one Command with a history finalization failure injected after host acceptance.
    @MainActor public func submitWithInjectedFinalizationFailure(_ command: Command) async -> HistorySubmissionResult {
        await submitGroupWithInjectedFinalizationFailure([command])
    }
    #endif

    @MainActor func encode(_ values: [Command], generation: UUID) async throws -> HistoryCommand {
        try session.requireHandle(epoch: epoch, generation: self.generation, operation: operation.erased)
        return try await operation.encodeValues(values.map(operation.capture), generation)
    }
}
