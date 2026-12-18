// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

import Foundation

extension HistoryAttachment {
    /// Connects a host-owned editor for one bounded field to this presentation.
    ///
    /// Keep this attachment alive and use its ``undoManager`` for document routing.
    /// The editor must call ``HistoryFieldBinding/performEdit(_:)`` around every
    /// mutation, including composition updates and live Undo and Redo.
    ///
    /// - Parameters:
    ///   - field: A stable declaration for one independently captured value in this session.
    ///   - liveUndoManager: A dedicated stack containing only this editor’s known live actions.
    ///     UndoKit reads availability from it. The host owns registration and invocation.
    ///   - capture: Reads an immutable value and whether text is marked, synchronously.
    ///     Limit input before allocating a large paste. Journal limits apply after capture.
    ///   - render: Displays the initial, restored or refreshed value without registering edits.
    ///   - retireLiveEdits: Retires only the host’s known live actions when the transaction ends.
    ///
    /// The attachment retains these callbacks until disconnection. Avoid retaining
    /// the attachment in them. Keep the editor alive through disconnection. Callbacks
    /// run on the main actor and must not reenter binding or lifecycle operations.
    /// A restored proposal needs explicit retry or discard before editing.
    /// Cancellation is checked after the initial read. A failed installation can
    /// leave an initial value on screen, but grants no right to mutate its journal.
    /// - Throws: `CancellationError` at the cancellation check, or a failure if the
    ///   presentation is occupied, unavailable or retired, the declaration conflicts
    ///   with a bound field, or recovery data cannot be read.
    public func bindField<Value>(
        _ field: HistoryField<Value>, liveUndoManager: UndoManager,
        capture: @escaping @MainActor () -> (value: Value, composing: Bool),
        render: @escaping @MainActor (Value) -> Void,
        retireLiveEdits: @escaping @MainActor () -> Void
    ) async throws -> HistoryFieldBinding<Value> {
        try requireCurrent()
        let coordinator = session.nativeCoordinator
        guard isAvailable, platform == nil else { throw coordinator.failure(.busy) }
        guard liveUndoManager !== coordinator.undoManager else { throw coordinator.failure(.invalidInput) }
        let binding = HistoryFieldBinding(
            attachment: self, field: field.id, live: liveUndoManager,
            capture: capture, render: render, retire: retireLiveEdits)
        platform = binding
        func validatePresentation() throws {
            try requireCurrent()
            guard isAvailable, platform === binding else { throw coordinator.failure(.busy) }
        }
        do {
            let prepared = try await coordinator.prepareFields([field], on: self)
            try Task.checkCancellation()
            try validatePresentation()
            binding.render(field: field.id, value: prepared.values[0])
            try validatePresentation()
            // Registration posts notifications which can synchronously close this window.
            coordinator.register(binding)
            try validatePresentation()
            coordinator.publishFields(prepared)
            coordinator.restoreTransaction(attachment: id, control: binding.control, field: field.id)
            coordinator.refreshAvailability()
            return binding
        } catch {
            coordinator.detach(attachment: id)
            binding.detach()
            if platform === binding { platform = nil }
            throw error
        }
    }
}

/// A host-owned editor’s connection to the shared History Session.
///
/// Bind it with ``HistoryAttachment/bindField(_:liveUndoManager:capture:render:retireLiveEdits:)``.
/// Retain the attachment with the presentation. Use its commit, retry, discard
/// and disconnect operations. The binding cannot be reused after disconnection.
@MainActor public final class HistoryFieldBinding<Value: Equatable & Sendable>: HistoryNativePlatformAdapter {
    private weak var attachment: HistoryAttachment?
    private let field: String
    private var live: UndoManager?
    private var read: (@MainActor () -> (value: Value, composing: Bool))?
    private var display: (@MainActor (Value) -> Void)?
    private var retireActions: (@MainActor () -> Void)?
    private var updating = false
    private var composing = false
    let attachmentID: UUID
    let undoManager: UndoManager
    fileprivate let control = UUID()
    var available = true

    fileprivate init(
        attachment: HistoryAttachment, field: String, live: UndoManager,
        capture: @escaping @MainActor () -> (value: Value, composing: Bool),
        render: @escaping @MainActor (Value) -> Void,
        retire: @escaping @MainActor () -> Void
    ) {
        self.attachment = attachment
        attachmentID = attachment.id
        undoManager = attachment.session.nativeCoordinator.undoManager
        self.field = field
        self.live = live
        read = capture
        display = render
        retireActions = retire
    }

    /// Reserves the field before invoking a synchronous editor mutation and captures it on return.
    ///
    /// Returns `false` without invoking the closure when another editor owns the draft,
    /// work is blocked, or the presentation is unavailable. An active composition
    /// may finish while a document request waits. During composition restrict the
    /// closure to updates from that input method. Do not start asynchronous work.
    ///
    /// A `true` result means the mutation ran. Inspect ``HistoryAttachment/status``
    /// for a subsequent capture failure, which blocks dependent work. Settlement
    /// and host acceptance happen separately.
    public func performEdit(_ change: @MainActor () -> Void) -> Bool {
        guard !updating, let attachment, attachment.platform === self, let read else { return false }
        let coordinator = attachment.session.nativeCoordinator
        guard coordinator.beginChange(
            attachment: attachmentID, control: control, field: field, composing: composing)
        else { return false }
        updating = true
        defer { updating = false }
        change()
        guard self.attachment === attachment, attachment.platform === self else { return true }
        let proposal = read()
        composing = proposal.composing
        coordinator.changed(
            attachment: attachmentID, control: control, field: field, value: proposal.value, composing: composing)
        return true
    }

    func capture(control: UUID) -> (value: Value, composing: Bool)? {
        guard control == self.control else { return nil }
        return read?()
    }

    func render(field: String, value: Value) {
        guard field == self.field else { return }
        updating = true
        defer { updating = false }
        composing = false
        display?(value)
    }

    func liveManager(control: UUID) -> UndoManager? { control == self.control ? live : nil }
    func publishAvailability() {}
    func retire(transaction: UUID) {
        composing = false
        retireActions?()
    }
    func detach() {
        available = false
        attachment = nil
        live = nil
        read = nil
        display = nil
        retireActions = nil
    }
}
