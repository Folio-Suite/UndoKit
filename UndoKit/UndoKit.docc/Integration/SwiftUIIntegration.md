# Present native history in SwiftUI

<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

Let SwiftUI compose the screen while a stable owner retains the editor, binding and session.

Use the document setup in <doc:FirstUndoGroup> and the appropriate native binding
from <doc:AppKitIntegration> or <doc:UIKitIntegration>. Pass the already bound
native editor to ``NativeHistorySwiftUIEditor`` and keep the document session
with its app owner.

## Keep native objects outside the view value

This presentation owner holds one bound native editor and publishes session
status. It shares the `NoteDocument` from the first guide. The platform-specific
parts are the native editor and binding.

```swift
import SwiftUI
import UndoKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor final class SwiftUINotePresentation: ObservableObject {
    private enum ConnectionError: Error {
        case connectionInProgress
    }

    #if canImport(AppKit)
    let editor = NativeHistoryAppKitTextView()
    @Published private(set) var binding: NativeHistoryAppKitBinding?
    #else
    let editor = NativeHistoryTextView()
    @Published private(set) var binding: NativeHistoryUIKitBinding?
    #endif
    @Published private(set) var status: HistorySessionStatus
    private let document: NoteDocument
    private var attachment: HistoryAttachment?

    init(document: NoteDocument) {
        self.document = document
        status = document.history.status
    }

    func connect() async throws {
        if attachment != nil {
            guard binding != nil else { throw ConnectionError.connectionInProgress }
            return
        }
        let attachment = try document.history.attach(owner: self) { owner, status in
            owner.status = status
        }
        self.attachment = attachment
        do {
            let body = try document.lease.field(.body, in: document.history)
            #if canImport(AppKit)
            editor.isRichText = false
            editor.allowsUndo = true
            binding = try await attachment.bindAppKit(editors: [(editor, body)])
            #else
            binding = try await attachment.bindUIKit(editors: [(editor, body)])
            #endif
        } catch {
            attachment.disconnect()
            self.attachment = nil
            throw error
        }
    }

    func disconnect() {
        binding?.disconnect()
        binding = nil
        attachment?.disconnect()
        attachment = nil
    }
}
```

Keep this owner in your application's scene/document model (for example with
`@StateObject`). Await `connect()` before presenting the editor and display any
opening error. A repeated call after binding succeeds returns normally, while an
overlapping call throws `ConnectionError.connectionInProgress`. The view observes
the existing owner:

```swift
@MainActor struct NoteEditor: View {
    @ObservedObject var presentation: SwiftUINotePresentation

    var body: some View {
        if let binding = presentation.binding {
            VStack {
                NativeHistorySwiftUIEditor(textView: presentation.editor)
                NoteUndoButtons(status: presentation.status)
                if presentation.status.isEditingBlocked {
                    Text("Editing is paused; check the document's recovery status.")
                }
            }
            .nativeHistory(binding)
        } else {
            ProgressView("Opening note…")
        }
    }
}
```

Supply a visible retry or discard decision when `status.requiresDraftDecision`
is true, and surface `status.issue` in your app's error presentation. See
<doc:RecoveryAndStorage> for the session's recovery entry points.

Give the wrapper exclusive visual placement of the editor. During view replacement,
one container presents the editor and surviving waiters receive it in order.
Keep the binding with its stable presentation owner through temporary disappearance.

## Route explicit Undo controls

The modifier supplies UndoKit's `nativeHistoryUndoManager` environment value
for toolbar controls.

```swift
import SwiftUI
import UndoKit

struct NoteUndoButtons: View {
    let status: HistorySessionStatus
    @Environment(\.nativeHistoryUndoManager) private var history

    var body: some View {
        HStack {
            Button("Undo") { history?.undo() }
                .disabled(!status.canUndo)
            Button("Redo") { history?.redo() }
                .disabled(!status.canRedo)
        }
    }
}
```

Place these controls **inside** the subtree receiving `.nativeHistory(binding)`.
Drive button state from the observed session status. On Mac, also supply the binding's
manager to the window or document responder route for Edit-menu commands and shortcuts.

> Tip: Keep one editor and binding per presentation across view rebuilds.
> Disconnect when the presentation retires. Await session closure at the
> document boundary.

## Run the complete apps

- [SwiftUI Mac](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUIApp)
- [SwiftUI iPhone/iPad](https://github.com/Folio-Suite/UndoKit/tree/main/Examples/DurableNotes/SwiftUI)

Both share the same durable Note/receipt host. They demonstrate rejected and
pending drafts, remounting, native Undo/Redo and explicit retry/discard decisions.

## Topics

- ``NativeHistorySwiftUIEditor``
- ``HistoryAttachment``
- ``HistorySessionStatus``
- <doc:RecoveryAndStorage>
