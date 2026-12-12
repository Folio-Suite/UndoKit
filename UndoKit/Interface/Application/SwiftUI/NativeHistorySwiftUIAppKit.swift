// SPDX-FileCopyrightText: 2026 the Folio Project
// SPDX-License-Identifier: MIT

#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import SwiftUI

/// Presents an existing AppKit-bound text view without replacing its native editor or Undo history.
/// Keep the `textView` and its binding in a stable window owner across SwiftUI value-view updates.
@MainActor public struct NativeHistorySwiftUIEditor: NSViewRepresentable {
    /// The AppKit container SwiftUI uses to present the existing editor.
    public typealias NSViewType = NSView
    private let presentation: NativeHistorySwiftUIEditorPresentation

    /// Presents an existing AppKit text view retained by the window owner.
    /// Use a bound editor for durable field editing. Each simultaneously
    /// visible presentation needs its own text view.
    public init(textView: NativeHistoryAppKitTextView) {
        presentation = NativeHistorySwiftUIEditorPresentation.forEditor(textView)
    }

    /// Creates a container and requests presentation of the window’s text view.
    public func makeNSView(context: Context) -> NSView {
        let container = NativeHistorySwiftUIEditorContainer(frame: .zero)
        container.present(presentation)
        return container
    }

    /// Updates the presentation while preserving the bound editor’s live Undo history.
    public func updateNSView(_ view: NSView, context: Context) {
        guard let container = view as? NativeHistorySwiftUIEditorContainer else { return }
        container.present(presentation)
    }

    /// Disconnects this container while the window owner retains the editor and binding.
    public static func dismantleNSView(_ view: NSView, coordinator: ()) {
        // SwiftUI value-view teardown releases only the host. The stable owner keeps the editor,
        // binding, live callbacks and session so ordinary reconstruction does not reset typing Undo.
        (view as? NativeHistorySwiftUIEditorContainer)?.detach()
    }
}

/// Weak editor keys preserve identity across independently reconstructed representable values.
/// The table and presentation never own the document, editor, binding, or native host.
@MainActor private final class NativeHistorySwiftUIEditorPresentation {
    private static let presentations = NSMapTable<NativeHistoryAppKitTextView, NativeHistorySwiftUIEditorPresentation>(
        keyOptions: .weakMemory, valueOptions: .strongMemory)
    weak var editor: NativeHistoryAppKitTextView?
    private let ownership = NativeHistoryPresentationOwnership()

    static func forEditor(_ editor: NativeHistoryAppKitTextView) -> NativeHistorySwiftUIEditorPresentation {
        if let existing = presentations.object(forKey: editor) { return existing }
        let presentation = NativeHistorySwiftUIEditorPresentation()
        presentation.editor = editor
        presentations.setObject(presentation, forKey: editor)
        return presentation
    }

    func attach(_ container: NativeHistorySwiftUIEditorContainer) { ownership.attach(container) }
    func detach(_ container: NativeHistorySwiftUIEditorContainer) { ownership.detach(container) }
}

@MainActor final class NativeHistorySwiftUIEditorContainer: NSView, NativeHistoryPresentationHost {
    private var presentation: NativeHistorySwiftUIEditorPresentation?
    private weak var mountedEditor: NativeHistoryAppKitTextView?
    var canMountPresentedEditor: Bool {
        guard let editor = presentation?.editor else { return false }
        return editor.superview == nil
    }
    private let diagnostic = NSTextField(
        wrappingLabelWithString: "This editor is already presented by another SwiftUI view.")
    private let scrollView = NSScrollView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        diagnostic.isHidden = false
        diagnostic.textColor = .secondaryLabelColor
        diagnostic.setAccessibilityLabel("Editor is already presented in another window")
        addSubview(diagnostic)
        diagnostic.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            diagnostic.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 8),
            diagnostic.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -8),
            diagnostic.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    fileprivate func present(_ presentation: NativeHistorySwiftUIEditorPresentation) {
        if self.presentation !== presentation {
            detach()
            self.presentation = presentation
        }
        presentation.attach(self)
    }

    func mountPresentedEditor() {
        guard let editor = presentation?.editor else { showUnavailableEditor(); return }
        mountedEditor = editor
        editor.isTemporarilyDetachedBySwiftUI = false
        diagnostic.isHidden = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scrollView.documentView = editor
    }

    func showUnavailableEditor() {
        removeEditor()
        diagnostic.stringValue = "The owning document no longer has this editor."
        diagnostic.isHidden = false
    }

    func detach() {
        let previous = presentation
        presentation = nil
        previous?.detach(self)
    }

    func unmountPresentedEditor() { removeEditor() }

    private func removeEditor() {
        mountedEditor?.isTemporarilyDetachedBySwiftUI = true
        if scrollView.documentView === mountedEditor { scrollView.documentView = nil }
        mountedEditor = nil
    }
}

private struct NativeHistoryAppKitUndoManagerKey: EnvironmentKey {
    static let defaultValue: UndoManager? = nil
}

extension EnvironmentValues {
    /// The optional routing manager for explicit SwiftUI Undo and Redo actions.
    /// The `nativeHistory(_:)` modifier supplies it. AppKit routes Edit menu
    /// actions through the responder chain.
    public var nativeHistoryUndoManager: UndoManager? {
        get { self[NativeHistoryAppKitUndoManagerKey.self] }
        set { self[NativeHistoryAppKitUndoManagerKey.self] = newValue }
    }
}

extension View {
    /// Publishes the binding’s routed manager as `nativeHistoryUndoManager`
    /// for explicit SwiftUI actions. Its route follows the focused editor.
    @MainActor public func nativeHistory(
        _ binding: NativeHistoryAppKitBinding
    ) -> some View {
        environment(\.nativeHistoryUndoManager, binding.undoManager)
    }
}
#endif
