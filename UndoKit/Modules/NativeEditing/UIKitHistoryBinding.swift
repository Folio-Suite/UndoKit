// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(UIKit)
import UIKit

/// Connects UIKit text editors to a shared History Session on the main actor.
///
/// Keep the binding and attachment with the scene owner. UIKit keeps live typing
/// Undo/Redo in each editor’s original manager. Commit or transfer to another bound
/// editor requests settlement of the field draft in the shared session.
///
/// ## Topics
///
/// ### Observe editing and availability
///
/// - ``status``
/// - ``isAvailable``
/// - ``permitsEditing``
/// - ``hasLiveTransaction``
/// - ``lastResult``
///
/// ### Route Undo and Redo
///
/// - ``undoManager``
/// - ``undoDocument()``
/// - ``redoDocument()``
///
/// ### Commit and await editing
///
/// - ``commit()``
/// - ``requestCommit()``
/// - ``waitForOperations()``
///
/// ### Resolve a draft
///
/// - ``retryDraft()``
/// - ``discardDraft()``
///
/// ### Disconnect a presentation or close the document
///
/// - ``disconnect()``
/// - ``close()``
///
/// ### Respond to text view events
///
/// - ``textViewDidBeginEditing(_:)``
/// - ``textView(_:shouldChangeTextIn:replacementText:)``
/// - ``textViewDidChange(_:)``
/// - ``textViewDidChangeSelection(_:)``
/// - ``textViewDidEndEditing(_:)``
@MainActor public final class NativeHistoryUIKitBinding: NSObject, UITextViewDelegate, HistoryNativePlatformAdapter {
    let session: HistorySession
    let attachmentID: UUID
    private weak var attachment: HistoryAttachment?
    var controls: [UIKitHistoryControl] = []
    var localControls: [UIKitHistoryControl] = []
    var observers: [NSObjectProtocol] = []
    var rendering = false
    var disconnected = false
    var pendingSwiftUIEditingEnd: (() -> Void)?
    var available = true
    /// A host-controlled gate for this presentation, initially true.
    /// Set it to false when this presentation loses access to the document.
    /// See ``status`` for the shared session’s editing and recovery state.
    public var isAvailable: Bool {
        get { available }
        set {
            available = newValue
            publishAvailability()
        }
    }
    lazy var toolbarFacade = UIKitHistoryUndoManager(
        owner: self, registrationManager: session.nativeCoordinator.undoManager)
    /// The responder facade that selects the focused editor’s manager or document history.
    /// A focused scratch editor keeps its own Undo/Redo even when its stack is empty.
    /// An active field editor keeps its live stack at the original value as well.
    /// Use ``undoDocument()`` and ``redoDocument()`` for explicit durable operations.
    public var undoManager: UndoManager { toolbarFacade }
    /// The shared session’s current editing and recovery state.
    /// For focused native Undo/Redo availability, query the routed ``undoManager``.
    public var status: HistorySessionStatus { session.status }
    /// Whether this attachment owns the session’s current native field transaction.
    /// This can remain true at the original value after live Undo.
    public var hasLiveTransaction: Bool { session.nativeCoordinator.hasLiveTransaction(attachment: attachmentID) }
    /// Whether this presentation is available, connected, and the session permits editing.
    /// Individual editors also check focus ownership and composition during admission.
    public var permitsEditing: Bool { available && !disconnected && !status.isEditingBlocked }
    /// The last result recorded by an awaited commit, document Undo/Redo, or draft retry.
    /// Callbacks that enqueue native operations leave this value unchanged, as do
    /// discard and checks that return before forwarding an operation to the session.
    public private(set) var lastResult: HistorySubmissionResult?
    init(attachment: HistoryAttachment) {
        self.attachment = attachment
        session = attachment.session
        attachmentID = attachment.id
        super.init()
    }
    func install(editors: [(NativeHistoryTextView, HistoryField<String>)], localEditors: [UITextView]) async throws {
        let all: [UITextView] = editors.map(\.0) + localEditors
        func unbound() -> Bool {
            all.allSatisfy {
                ($0 as? NativeHistoryTextView)?.historyFacade == nil && !($0.delegate is NativeHistoryUIKitBinding)
            }
        }
        guard !editors.isEmpty, Set(all.map(ObjectIdentifier.init)).count == all.count, unbound()
        else { throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable) }
        guard let attachment else { throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable) }
        let prepared = try await session.nativeCoordinator.prepareFields(editors.map(\.1), on: attachment)
        try attachment.requireAvailable()
        // Another attachment can finish while a field read is suspended.
        guard unbound() else { throw HistoryFailure(.invalidInput, stage: .admission, disposition: .usable) }
        for (index, pair) in editors.enumerated() {
            let (editor, field) = pair
            let control = UIKitHistoryControl(editor: editor, field: field.id)
            control.facade = UIKitHistoryUndoManager(
                owner: self, editor: editor, registrationManager: session.nativeCoordinator.undoManager)
            controls.append(control)
            render(control: control, value: prepared.values[index])
            editor.historyFacade = control.facade
            editor.delegate = self
        }
        for editor in localEditors {
            localControls.append(UIKitHistoryControl(editor: editor, field: nil))
            editor.delegate = self
        }
        session.nativeCoordinator.register(self)
        try attachment.requireAvailable()
        session.nativeCoordinator.publishFields(prepared)
        for control in controls {
            session.nativeCoordinator.restoreTransaction(
                attachment: attachmentID, control: control.id, field: control.field!)
        }
        observeNativeManagers()
        session.nativeCoordinator.refreshAvailability()
    }
    private var hasMarkedText: Bool { controls.contains { $0.editor?.markedTextRange != nil } }
    private func compositionRefusal() -> HistorySubmissionResult {
        .unexecuted(HistoryFailure(.busy, stage: .admission, disposition: .usable))
    }
    /// Settles the shared session’s active field draft and returns its submission result.
    /// While this presentation is unavailable or a bound editor has marked text,
    /// the call returns `.unexecuted` with a busy failure. Check ``status`` after
    /// acceptance because an authoritative refresh can still block editing.
    public func commit() async -> HistorySubmissionResult {
        guard available, !hasMarkedText else { return compositionRefusal() }
        guard !disconnected else { return retired() }
        let result = await session.settleEditing()
        lastResult = result
        return result
    }
    /// Settles the shared session’s active field draft before requesting durable Undo.
    /// A rejected or unresolved draft stops this invocation before it reaches older
    /// history. Returns `.unexecuted` with a busy failure when this presentation is
    /// unavailable or a bound editor has marked text.
    public func undoDocument() async -> HistorySubmissionResult {
        guard available, !hasMarkedText else { return compositionRefusal() }
        guard !disconnected else { return retired() }
        let result = await session.undo()
        lastResult = result
        return result
    }
    /// Settles the shared session’s active field draft before requesting durable Redo.
    /// A rejected or unresolved draft stops this invocation. Acceptance of a new
    /// group can change which Redo is eligible. Returns `.unexecuted` with a busy
    /// failure when this presentation is unavailable or a bound editor has marked text.
    public func redoDocument() async -> HistorySubmissionResult {
        guard available, !hasMarkedText else { return compositionRefusal() }
        guard !disconnected else { return retired() }
        let result = await session.redo()
        lastResult = result
        return result
    }
    /// Explicitly retries a retained draft through its registered field mapping.
    /// When prepared work may have run, its identity remains bound to the draft.
    /// Use the session’s `reconcile()` to resolve an outstanding host outcome first.
    public func retryDraft() async -> HistorySubmissionResult {
        guard !disconnected else { return retired() }
        let result = await session.nativeCoordinator.retryDraft()
        lastResult = result
        return result
    }
    /// Refreshes retained drafts from authoritative field values and discards them
    /// when safe. Possible host effects must be resolved before discard. A successful
    /// discard returns `.noChange` because it creates no semantic Action.
    public func discardDraft() async -> HistorySubmissionResult {
        guard !disconnected else { return retired() }
        return await session.nativeCoordinator.discardDraft()
    }
    private func retired() -> HistorySubmissionResult {
        .unexecuted(HistoryFailure(.identityConflict, stage: .admission, disposition: .usable))
    }
    /// Waits for the shared session’s native callback requests already tracked at entry.
    /// A deferred composition boundary may enqueue later. For an explicit operation
    /// result, await ``commit()``, ``undoDocument()``, or ``redoDocument()`` directly.
    public func waitForOperations() async { await session.waitForNativeOperations() }
    /// Requests closure of the shared session and safeguards draft and delivery evidence.
    /// Call on a connected binding at the document ownership boundary, outside
    /// session and host callbacks. Inspect ``status`` after the call returns.
    public func close() async {
        guard !disconnected else { return }
        await session.close()
    }
    /// Detaches this presentation and captures its active draft for shared-session recovery.
    /// The session stays open. A retained draft restores values and requires an
    /// explicit decision. Its live Undo callbacks belong to the prior editor.
    public func disconnect() { attachment?.disconnect() }
    /// Attempts to queue settlement of the active draft from a synchronous callback.
    /// A true result means the binding attempted to enqueue. If marked text defers
    /// settlement, this returns false and the coordinator can request it once
    /// composition ends. Use ``commit()`` when the caller needs a submission result.
    @discardableResult public func requestCommit() -> Bool {
        guard !disconnected else { return false }
        return session.nativeCoordinator.requestSettlement(attachment: attachmentID)
    }
    func capture(control: UUID) -> (value: String, composing: Bool)? {
        guard let editor = controls.first(where: { $0.id == control })?.editor else { return nil }
        return (editor.text ?? "", editor.markedTextRange != nil)
    }
    func render(field: String, value: String) {
        for control in controls where control.field == field { render(control: control, value: value) }
    }
    private func render(control: UIKitHistoryControl, value: String) {
        guard let editor = control.editor, editor.text != value else { return }
        rendering = true
        defer { rendering = false }
        let selection = editor.selectedRange
        editor.text = value
        let start = min(selection.location, value.utf16.count)
        editor.selectedRange = NSRange(location: start, length: min(selection.length, value.utf16.count - start))
    }
    func liveManager(control: UUID) -> UndoManager? {
        (controls.first { $0.id == control }?.editor as? NativeHistoryTextView)?.originalUndoManager
    }
    func retire(transaction: UUID) {
        // Only the coordinator's matching transaction can retire a known live stack.
        for control in controls { (control.editor as? NativeHistoryTextView)?.originalUndoManager?.removeAllActions() }
        publishAvailability()
    }
    func detach() {
        guard !disconnected else { return }
        disconnected = true
        pendingSwiftUIEditingEnd = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        for control in controls {
            if let editor = control.editor as? NativeHistoryTextView, editor.historyFacade === control.facade {
                editor.historyFacade = nil
            }
            if control.editor?.delegate === self { control.editor?.delegate = control.previousDelegate }
            control.facade?.owner = nil
        }
        for control in localControls where control.editor?.delegate === self {
            control.editor?.delegate = control.previousDelegate
        }
        controls.removeAll()
        localControls.removeAll()
    }
    /// Admits a proposed UIKit text change against shared-session editing state.
    /// Registered scratch editors are always admitted by this delegate.
    public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String)
        -> Bool {
        if localControls.contains(where: { $0.editor === textView }) { return true }
        pendingSwiftUIEditingEnd?()
        pendingSwiftUIEditingEnd = nil
        guard let control = controls.first(where: { $0.editor === textView }), let field = control.field else {
            return false
        }
        return session.nativeCoordinator.beginChange(
            attachment: attachmentID, control: control.id, field: field, composing: textView.markedTextRange != nil)
    }
    /// Captures a bound editor’s changed text and marked-text state for draft recovery.
    /// Authoritative renders skip draft capture.
    public func textViewDidChange(_ textView: UITextView) {
        if !rendering, let control = controls.first(where: { $0.editor === textView }), let field = control.field {
            _ = session.nativeCoordinator.beginChange(
                attachment: attachmentID, control: control.id, field: field, composing: textView.markedTextRange != nil)
            session.nativeCoordinator.changed(
                attachment: attachmentID, control: control.id, field: field,
                value: textView.text ?? "", composing: textView.markedTextRange != nil)
        }
        publishAvailability()
    }
    /// Treats focus entering a different bound editor as a settlement boundary.
    /// The preceding transaction must settle before the newly focused editor can edit.
    public func textViewDidBeginEditing(_ textView: UITextView) {
        pendingSwiftUIEditingEnd?()
        pendingSwiftUIEditingEnd = nil
        if let control = controls.first(where: { $0.editor === textView }) {
            session.nativeCoordinator.focusBoundary(attachment: attachmentID, beginningControl: control.id)
        }
        publishAvailability()
    }
    /// Reports editing end and refreshes native availability.
    /// SwiftUI-managed views defer the callback so temporary remounts can be ignored.
    /// Use ``commit()`` when settlement must finish independently of focus changes.
    public func textViewDidEndEditing(_ textView: UITextView) {
        guard let editor = textView as? NativeHistoryTextView, editor.isManagedBySwiftUI else {
            finishEditingBoundary(for: textView)
            return
        }
        // SwiftUI can remove and remount the editor in this turn. Check the
        // generation after that handoff so an old visibility event cannot settle it.
        let generation = editor.swiftUIPresentationGeneration
        pendingSwiftUIEditingEnd = { [weak self, weak editor] in
            guard let self, let editor, generation == editor.swiftUIPresentationGeneration,
                !editor.isTemporarilyDetachedBySwiftUI, editor.window != nil
            else { return }
            self.finishEditingBoundary(for: editor)
        }
        DispatchQueue.main.async { [weak self] in
            self?.pendingSwiftUIEditingEnd?()
            self?.pendingSwiftUIEditingEnd = nil
        }
    }
    private func finishEditingBoundary(for textView: UITextView) {
        if let control = controls.first(where: { $0.editor === textView }) {
            session.nativeCoordinator.focusBoundary(attachment: attachmentID, beginningControl: control.id)
        }
        publishAvailability()
    }
    /// Refreshes native availability and captures composition changes in an active draft.
    public func textViewDidChangeSelection(_ textView: UITextView) {
        if let control = controls.first(where: { $0.editor === textView }), let field = control.field,
            hasLiveTransaction {
            session.nativeCoordinator.changed(
                attachment: attachmentID, control: control.id, field: field,
                value: textView.text ?? "", composing: textView.markedTextRange != nil)
        }
        publishAvailability()
    }
}

@MainActor final class UIKitHistoryControl {
    let id = UUID()
    weak var editor: UITextView?
    weak var previousDelegate: (any UITextViewDelegate)?
    let field: String?
    var facade: UIKitHistoryUndoManager?
    var lastAvailability = ""
    init(editor: UITextView, field: String?) {
        self.editor = editor
        self.field = field
        previousDelegate = editor.delegate
    }
}
#endif
