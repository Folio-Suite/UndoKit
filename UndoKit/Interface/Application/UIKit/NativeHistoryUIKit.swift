// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(UIKit)
import UIKit

/// Standard UITextView editing with a supplied native history facade.
/// UIKit owns input, selection, composition, paste, and live undo registrations.
@MainActor public final class NativeHistoryTextView: UITextView {
    weak var historyFacade: UndoManager?
    var isManagedBySwiftUI = false
    var isTemporarilyDetachedBySwiftUI = false
    var swiftUIPresentationGeneration: UInt = 0
    func detachSwiftUIPresentation() {
        isTemporarilyDetachedBySwiftUI = true
        swiftUIPresentationGeneration &+= 1
    }
    var originalUndoManager: UndoManager? { super.undoManager }
    /// The bound editor’s routing facade, or UIKit’s manager when unbound.
    public override var undoManager: UndoManager? { historyFacade ?? super.undoManager }
}

extension HistoryAttachment {
    /// Binds UIKit text views to fields in this attachment’s History Session.
    ///
    /// Supply at least one unbound field editor and pass each view once. Field
    /// declarations must belong to this session. Installation replaces field
    /// editor text with the registered value or a retained draft. The binding
    /// becomes the delegate of every supplied view and restores prior delegates
    /// on detach if it is still the delegate. Scratch editors keep local Undo.
    ///
    /// Keep the attachment available throughout installation. An unavailable
    /// attachment fails with `.busy` before the first read or at the next
    /// availability check. A view claimed by another binding, including a scratch
    /// view, fails the batch with `.invalidInput`. A late failure can leave
    /// initial text visible. Wait for success before enabling input.
    ///
    /// Retain the editors, attachment, and binding in the scene owner. Expose
    /// the attachment’s Undo manager through the normal UIKit responder route.
    public func bindUIKit(
        editors: [(NativeHistoryTextView, HistoryField<String>)],
        localEditors: [UITextView] = []
    ) async throws -> NativeHistoryUIKitBinding {
        guard !disconnected, isAvailable, platform == nil else {
            throw HistoryFailure(.busy, stage: .admission, disposition: .usable)
        }
        try requireCurrent()
        let binding = NativeHistoryUIKitBinding(attachment: self)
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
