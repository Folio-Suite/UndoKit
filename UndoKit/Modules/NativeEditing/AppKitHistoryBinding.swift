// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit)
import AppKit

/// Connects AppKit text editors to a shared History Session on the main actor.
///
/// Keep the binding and attachment with the window owner. AppKit stores live typing
/// Undo/Redo in a dedicated manager. Commit, editing end, or focus entering another
/// bound editor requests settlement of the field draft. The shared session owns
/// the durable Undo Group and draft recovery.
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
/// - ``settleEditing()``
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
@MainActor public final class NativeHistoryAppKitBinding: HistoryNativePlatformAdapter, AppKitEditingAdmission {
    let session: HistorySession
    let attachmentID: UUID
    private weak var attachment: HistoryAttachment?
    var controls: [AppKitHistoryControl] = []
    private var localControls: [AppKitHistoryControl] = []
    var observers: [NSObjectProtocol] = []
    let liveManager = UndoManager()
    var disconnected = false
    var rendering = false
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
    private lazy var documentFacade = AppKitHistoryUndoManager(
        owner: self, registrationManager: liveManager, unknownManager: session.nativeCoordinator.undoManager)
    /// The responder facade that selects the focused editor’s manager or document history.
    /// A focused scratch editor keeps its own Undo/Redo even when its stack is empty.
    /// An active field editor keeps its live stack at the original value as well.
    /// Use ``undoDocument()`` and ``redoDocument()`` for explicit durable operations.
    public var undoManager: UndoManager { documentFacade }
    /// The shared session’s current editing and recovery state.
    /// For focused native Undo/Redo availability, query the routed ``undoManager``.
    public var status: HistorySessionStatus { session.status }
    /// Whether this attachment owns the session’s current native field transaction.
    /// This can remain true at the original value after live Undo.
    public var hasLiveTransaction: Bool { session.nativeCoordinator.hasLiveTransaction(attachment: attachmentID) }
    /// The last result recorded by an awaited commit, document Undo/Redo, or draft retry.
    /// Callbacks that enqueue native operations leave this value unchanged, as do
    /// discard and checks that return before forwarding an operation to the session.
    public private(set) var lastResult: HistorySubmissionResult?
    /// Whether this presentation is available, connected, and the session permits editing.
    /// Individual editors also check focus ownership and composition during admission.
    public var permitsEditing: Bool {
        available && !disconnected && !session.status.isEditingBlocked
    }
    init(attachment: HistoryAttachment) {
        self.attachment = attachment
        session = attachment.session
        attachmentID = attachment.id
        liveManager.levelsOfUndo = 0
    }
    func install(
        editors: [(NativeHistoryAppKitTextView, HistoryField<String>)], localEditors: [NativeHistoryAppKitTextView]
    ) async throws {
        let all = editors.map(\.0) + localEditors
        func unbound() -> Bool {
            all.allSatisfy { $0.historyFacade == nil }
        }
        guard !editors.isEmpty, Set(all.map(ObjectIdentifier.init)).count == all.count, unbound()
        else { throw invalidInput() }
        guard let attachment else { throw HistoryFailure(.identityConflict, stage: .admission, disposition: .usable) }
        let prepared = try await session.nativeCoordinator.prepareFields(editors.map(\.1), on: attachment)
        try attachment.requireAvailable()
        // Another attachment can finish while a field read is suspended.
        guard unbound() else { throw invalidInput() }
        for (index, pair) in editors.enumerated() {
            let (editor, field) = pair
            let control = AppKitHistoryControl(editor: editor, field: field.id, manager: liveManager)
            control.facade = AppKitHistoryUndoManager(
                owner: self, editor: editor, registrationManager: liveManager,
                unknownManager: session.nativeCoordinator.undoManager)
            editor.historyFacade = control.facade
            editor.editingAdmission = self
            controls.append(control)
            render(control: control, value: prepared.values[index])
        }
        for editor in localEditors {
            let manager = UndoManager()
            let control = AppKitHistoryControl(editor: editor, field: nil, manager: manager)
            control.facade = AppKitHistoryUndoManager(owner: self, editor: editor, registrationManager: manager)
            editor.historyFacade = control.facade
            localControls.append(control)
        }
        session.nativeCoordinator.register(self)
        try attachment.requireAvailable()
        session.nativeCoordinator.publishFields(prepared)
        for control in controls {
            session.nativeCoordinator.restoreTransaction(
                attachment: attachmentID, control: control.id, field: control.field!)
        }
        observeEditors()
        session.nativeCoordinator.refreshAvailability()
    }
    private var hasMarkedText: Bool { controls.contains { $0.editor?.hasMarkedText() == true } }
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
    /// Detaches this presentation and captures its active draft for shared-session recovery.
    /// The session stays open. A retained draft restores values and requires an
    /// explicit decision. Its live Undo callbacks belong to the prior editor.
    public func disconnect() { attachment?.disconnect() }
    /// Requests closure of the shared session and safeguards draft and delivery evidence.
    /// Call on a connected binding at the document ownership boundary, outside
    /// session and host callbacks. Inspect ``status`` after the call returns.
    public func close() async {
        guard !disconnected else { return }
        await session.close()
    }
    /// Requests settlement from a synchronous callback. See ``settleEditing()``.
    @discardableResult public func requestCommit() -> Bool { settleEditing() }
    /// Attempts to queue settlement of the active draft at a native boundary.
    /// A true result means the binding attempted to enqueue. If marked text defers
    /// settlement, this returns false and the coordinator can request it once
    /// composition ends. Use ``commit()`` when the caller needs a submission result.
    @discardableResult public func settleEditing() -> Bool {
        guard !disconnected else { return false }
        return session.nativeCoordinator.requestSettlement(attachment: attachmentID)
    }
    func admitChange(in editor: NativeHistoryAppKitTextView) -> Bool {
        guard !rendering, let control = controls.first(where: { $0.editor === editor }), let field = control.field
        else { return !rendering }
        return session.nativeCoordinator.beginChange(
            attachment: attachmentID, control: control.id, field: field, composing: editor.hasMarkedText())
    }
    func capture(control: UUID) -> (value: String, composing: Bool)? {
        guard let editor = controls.first(where: { $0.id == control })?.editor else { return nil }
        return (editor.string, editor.hasMarkedText())
    }
    func render(field: String, value: String) {
        for control in controls where control.field == field { render(control: control, value: value) }
    }
    private func render(control: AppKitHistoryControl, value: String) {
        guard let editor = control.editor, editor.string != value else { return }
        rendering = true
        defer { rendering = false }
        let selections = editor.selectedRanges.map(\.rangeValue)
        editor.string = value
        editor.selectedRanges = selections.map { selection in
            let start = min(selection.location, value.utf16.count)
            return NSValue(range: NSRange(location: start, length: min(selection.length, value.utf16.count - start)))
        }
    }
    func liveManager(control: UUID) -> UndoManager? {
        controls.contains(where: { $0.id == control }) ? liveManager : nil
    }
    func retire(transaction: UUID) {
        // Break AppKit’s coalescing before clearing its known native registrations.
        // A following edit then starts a fresh live stack on the same control.
        controls.compactMap(\.editor).forEach { $0.breakUndoCoalescing() }
        liveManager.removeAllActions()
        publishAvailability()
    }
    func detach() {
        guard !disconnected else { return }
        disconnected = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        for control in controls + localControls {
            if let editor = control.editor, editor.historyFacade === control.facade {
                editor.breakUndoCoalescing()
                editor.historyFacade = nil
                editor.editingAdmission = nil
            }
            control.facade?.owner = nil
        }
        controls.removeAll()
        localControls.removeAll()
    }
    func publishAvailability() {
        guard !disconnected else { return }
        NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: documentFacade)
        for control in controls + localControls {
            guard let facade = control.facade else { continue }
            let signature = "\(facade.canUndo)|\(facade.canRedo)|\(facade.undoActionName)|\(facade.redoActionName)"
            if signature != control.lastAvailability {
                control.lastAvailability = signature
                NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: facade)
                NSApp.mainMenu?.update()
            }
        }
    }
    private func selectedManager(for editor: NativeHistoryAppKitTextView?) -> UndoManager? {
        let selected =
            editor ?? (controls + localControls).compactMap(\.editor).first { $0.window?.firstResponder === $0 }
        // Scratch focus owns the entire route, including an empty stack.
        if let local = localControls.first(where: { $0.editor === selected }) { return local.manager }
        guard available, !disconnected else { return nil }
        let control = controls.first { $0.editor === selected }
        guard !controls.contains(where: { $0.editor?.hasMarkedText() == true }) else { return nil }
        if let live = session.nativeCoordinator.liveManager(attachment: attachmentID, control: control?.id) {
            guard let control,
                session.nativeCoordinator.permitsEditing(
                    attachment: attachmentID, control: control.id, composing: false)
            else { return nil }
            return live
        }
        return session.nativeCoordinator.undoManager
    }
    fileprivate func recognizes(_ target: Any) -> Bool {
        controls.contains {
            guard let editor = $0.editor else { return false }
            return target as AnyObject === editor || target as AnyObject === editor.textStorage
        }
    }
    fileprivate func canUndo(editor: NativeHistoryAppKitTextView?, undo: Bool) -> Bool {
        guard let manager = selectedManager(for: editor) else { return false }
        return undo ? manager.canUndo : manager.canRedo
    }
    fileprivate func name(editor: NativeHistoryAppKitTextView?, undo: Bool) -> String {
        guard let manager = selectedManager(for: editor) else { return "" }
        return undo ? manager.undoActionName : manager.redoActionName
    }
    fileprivate func invoke(editor: NativeHistoryAppKitTextView?, undo: Bool) {
        guard let manager = selectedManager(for: editor), undo ? manager.canUndo : manager.canRedo else { return }
        if undo { manager.undo() } else { manager.redo() }
        if let control = controls.first(where: { $0.editor === editor }), let field = control.field,
            let value = capture(control: control.id) {
            session.nativeCoordinator.changed(
                attachment: attachmentID, control: control.id, field: field, value: value.value,
                composing: value.composing)
        }
        publishAvailability()
    }
    private func invalidInput() -> HistoryFailure {
        HistoryFailure(.invalidInput, stage: .admission, disposition: .usable)
    }
}

@MainActor final class AppKitHistoryControl {
    let id = UUID()
    weak var editor: NativeHistoryAppKitTextView?
    let field: String?
    let manager: UndoManager
    var facade: AppKitHistoryUndoManager?
    var lastAvailability = ""
    init(editor: NativeHistoryAppKitTextView, field: String?, manager: UndoManager) {
        self.editor = editor
        self.field = field
        self.manager = manager
    }
}

@MainActor final class AppKitHistoryUndoManager: UndoManager {
    weak var owner: NativeHistoryAppKitBinding?
    weak var editor: NativeHistoryAppKitTextView?
    let registrationManager: UndoManager
    let unknownManager: UndoManager?
    init(
        owner: NativeHistoryAppKitBinding, editor: NativeHistoryAppKitTextView? = nil,
        registrationManager: UndoManager, unknownManager: UndoManager? = nil
    ) {
        self.owner = owner
        self.editor = editor
        self.registrationManager = registrationManager
        self.unknownManager = unknownManager
        super.init()
    }
    private func destination(_ target: Any) -> UndoManager {
        // AppKit sends text registrations to the facade. Only exact known text
        // targets share the stack that settlement is allowed to clear.
        if unknownManager == nil || owner?.recognizes(target) == true { return registrationManager }
        return unknownManager!
    }
    override var groupsByEvent: Bool {
        get { registrationManager.groupsByEvent }
        set { registrationManager.groupsByEvent = newValue }
    }
    override var groupingLevel: Int { registrationManager.groupingLevel }
    override var isUndoing: Bool { registrationManager.isUndoing }
    override var isRedoing: Bool { registrationManager.isRedoing }
    override var isUndoRegistrationEnabled: Bool { registrationManager.isUndoRegistrationEnabled }
    override var levelsOfUndo: Int {
        get { registrationManager.levelsOfUndo }
        set { registrationManager.levelsOfUndo = newValue }
    }
    override var runLoopModes: [RunLoop.Mode] {
        get { registrationManager.runLoopModes }
        set { registrationManager.runLoopModes = newValue }
    }
    override func beginUndoGrouping() { registrationManager.beginUndoGrouping() }
    override func endUndoGrouping() { registrationManager.endUndoGrouping() }
    override func disableUndoRegistration() { registrationManager.disableUndoRegistration() }
    override func enableUndoRegistration() { registrationManager.enableUndoRegistration() }
    override func setActionName(_ actionName: String) { registrationManager.setActionName(actionName) }
    override func removeAllActions() { registrationManager.removeAllActions() }
    override func removeAllActions(withTarget target: Any) { registrationManager.removeAllActions(withTarget: target) }
    override func prepare(withInvocationTarget target: Any) -> Any {
        destination(target).prepare(withInvocationTarget: target)
    }
    override var canUndo: Bool { owner?.canUndo(editor: editor, undo: true) ?? false }
    override var canRedo: Bool { owner?.canUndo(editor: editor, undo: false) ?? false }
    override var undoActionName: String { owner?.name(editor: editor, undo: true) ?? "" }
    override var redoActionName: String { owner?.name(editor: editor, undo: false) ?? "" }
    override func undo() { owner?.invoke(editor: editor, undo: true) }
    override func redo() { owner?.invoke(editor: editor, undo: false) }
    override func __registerUndoWithTarget(_ target: Any, handler: @escaping @MainActor @Sendable (Any) -> Void) {
        destination(target).__registerUndoWithTarget(target, handler: handler)
    }
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        destination(target).registerUndo(withTarget: target, selector: selector, object: anObject)
    }
}
#endif
