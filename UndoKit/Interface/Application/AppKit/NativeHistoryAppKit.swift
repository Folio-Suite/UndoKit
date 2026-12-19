// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit)
import AppKit

/// Standard AppKit text editing with UndoKit routing for durable document history.
/// AppKit retains ownership of input, selection, marked text and live Undo callbacks.
@MainActor public final class NativeHistoryAppKitTextView: NSTextView {
    var isTemporarilyDetachedBySwiftUI = false
    weak var historyFacade: UndoManager?
    weak var editingAdmission: (any AppKitEditingAdmission)?
    var originalUndoManager: UndoManager? { super.undoManager }
    /// The bound editor’s routing facade, or AppKit’s manager when unbound.
    public override var undoManager: UndoManager? { historyFacade ?? super.undoManager }
    /// Handles the standard AppKit Undo action through this editor’s current manager.
    @objc public func undo(_ sender: Any?) { undoManager?.undo() }
    /// Handles the standard AppKit Redo action through this editor’s current manager.
    @objc public func redo(_ sender: Any?) { undoManager?.redo() }
    /// Validates Undo and Redo against the editor’s current route.
    /// Other actions use AppKit’s standard validation.
    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) { return undoManager?.canUndo ?? false }
        if item.action == #selector(redo(_:)) { return undoManager?.canRedo ?? false }
        return super.validateUserInterfaceItem(item)
    }
    /// Checks field editing admission before AppKit validates a change to multiple ranges.
    public override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard editingAdmission?.admitChange(in: self) ?? true else { return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }
    /// Checks field editing admission before AppKit validates a change to a single range.
    public override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard editingAdmission?.admitChange(in: self) ?? true else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }
}

@MainActor protocol AppKitEditingAdmission: AnyObject {
    func admitChange(in editor: NativeHistoryAppKitTextView) -> Bool
}

extension HistoryAttachment {
    /// Binds AppKit text views to fields in this attachment’s History Session.
    ///
    /// Supply at least one field editor and pass each view once. Views must be
    /// unbound, and field declarations must belong to this session. Installation
    /// replaces bound editor text with the registered value or a retained draft.
    /// Scratch editors get isolated local Undo stacks.
    ///
    /// Keep the attachment available throughout installation. An unavailable
    /// attachment fails with `.busy` before the first read or at the next
    /// availability check. A view claimed by another binding, including a scratch
    /// view, fails the batch with `.invalidInput`. A late failure can leave
    /// initial text visible. Wait for success before enabling input.
    ///
    /// Retain the editors, attachment, and binding in the window owner. Expose
    /// the attachment’s Undo manager through the normal AppKit responder route.
    /// AppKit uses registrations targeted at the bound editor or its text storage
    /// for live Undo. Use typed Commands for application edits.
    public func bindAppKit(
        editors: [(NativeHistoryAppKitTextView, HistoryField<String>)],
        localEditors: [NativeHistoryAppKitTextView] = []
    ) async throws -> NativeHistoryAppKitBinding {
        guard !disconnected, isAvailable, platform == nil else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        try requireCurrent()
        let binding = NativeHistoryAppKitBinding(attachment: self)
        platform = binding
        do {
            try await binding.install(editors: editors, localEditors: localEditors)
            return binding
        } catch {
            session.nativeCoordinator.detach(attachment: id)
            binding.detach()
            if platform === binding { platform = nil }
            throw error
        }
    }
}
#endif
