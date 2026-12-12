<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# SwiftUI macOS editing

Use `NativeHistorySwiftUIEditor(textView:)` to present a supported
`NativeHistoryAppKitTextView` inside SwiftUI. Create and retain the editor,
`HistorySession` attachment, and `NativeHistoryAppKitBinding` in a stable
window owner. The application retains its `HistorySessions` collection. The
[AppKit binding contract](appkit-history-binding.md) remains authoritative for
settlement, recovery, marked text and unknown registrations.

```swift
if let binding = document.binding {
    NativeHistorySwiftUIEditor(textView: document.bodyEditor)
        .nativeHistory(binding)
}
```

The editor's standard responder actions route native Edit menu and keyboard
Undo/Redo. The `.nativeHistory(binding)` modifier publishes
`EnvironmentValues.nativeHistoryUndoManager` for SwiftUI buttons. Read
`canUndo` and `canRedo` from the same manager that the button will invoke.
Use session status to present editing and recovery state.

Identity changes can make SwiftUI create a replacement representation before
it dismantles the old one. The replacement waits for that release and then mounts
the same native editor and manager. A simultaneous second representation waits
with an unavailable-editor message. Give each visible window its own editor and
share the session if those windows edit the same document. The editor keeps its
native typing history across remounts even if it loses focus.

Commit, editing end, and focus entering another bound editor can request
settlement. A transient SwiftUI detach preserves the open transaction. On actual
window teardown, disconnect the binding to capture and journal its draft. When
the document closes, await session closure and check its status. The application
collection retains blocked sessions for recovery. A restored draft requires an
explicit retry or discard decision.

See the [runnable SwiftUI Mac host](../Examples/DurableNotes/SwiftUIApp/README.md)
for installation, repeatable checks, identity evidence and qualification limits.

On iPhone and iPad the same view and environment APIs wrap UIKit controls,
with the original native Undo manager and UIKit focus behavior. See the
[SwiftUI iPhone and iPad sample](../Examples/DurableNotes/SwiftUI/README.md).
