<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# One paragraph in two AppKit windows

Use the **application API** when the host owns a custom text view and wants
UndoKit to protect live edits across windows. The [editor](Sources/ParagraphEditor/ParagraphView.swift)
owns input, selection, formatting and Undo for live edits. The [document](Sources/ParagraphEditor/Book.swift)
gives each window its own attachment to one History Session. The
[host](Sources/ParagraphEditor/DocumentHost.swift) saves changes and their receipts together.

Choose the **transaction API** instead when the app already handles all draft
recovery, timing and cross-window coordination. Submit complete Commands through
`HistoryTransactions` on a directly owned `HistoryEngine`. Use `session.advanced`
for a coordinated copy of an existing session. Each history scope has one owner.

## Run on a Mac

From the repository root in a graphical login session, run the following.

```sh
scratch="$HOME/Library/Developer/Xcode/DerivedData/UndoKit/ParagraphEditor"
swift run --package-path Examples/ParagraphEditor --scratch-path "$scratch" ParagraphEditor
```

The app opens a fresh scratch document. It prints its temporary directory and
the destination of each saved copy. Use fictional text. Quit with Command-Q.
The example leaves these temporary files available for inspection.

1. In A, “Ra” starts bold and the underline on “i” marks independent semantic
   emphasis. Select “Rain” and press Command-B. Confirm that “i” stays underlined.
   B continues showing committed text. **Document → Save Copy** should refuse.
2. Move the insertion point to the end and type an “x”. Press Command-Z twice
   to undo the typing and formatting. Redo should still work at the original
   value. Redo both changes, then choose **Document → Commit** in A. Both
   windows should display the same result with one host change. **Save Copy**
   should now succeed. Repeat an edit and switch to B. Ending the edit or
   leaving A also asks the session to commit.
3. Use **Document → Undo Group** to reverse the settled group. Compare this
   with **Edit → Undo** in A during live input. Toggle Flag submits an ordinary
   typed Command through the same session.
4. Paste a single line that fits. Try a newline and a paste that would exceed
   1,024 UTF-16 units. Both should leave the value unchanged. The example
   accepts plain-text paste and does not import attachments or arbitrary styling.

### Check the Edit menu in both windows

In a graphical login session, run the following with the same scratch path.
If the app starts in the background, bring window A forward within five seconds.

```sh
swift run --package-path Examples/ParagraphEditor --scratch-path "$scratch" ParagraphEditor --check-routing
```

The check invokes **Edit → Bold** through AppKit with no explicit target,
switches the key window from A to B, waits for one accepted edit and invokes
Bold again. It verifies that each window receives only its own live edit.
It discards the second draft, closes the scratch document and prints
`Routing check passed`. The menu actions are programmatic.

### Live input method check

With a Japanese input source available, use physical keys in A to compose
“ka”. While text is marked, use the Document menu to request Undo Group
or Toggle Flag. Finish the conversion to “か”. The change must settle before
the waiting operation. Repeat with Save Copy and verify no partial copy.
Try focusing B as well. Record whether the input method commits on focus
change before B receives the request. Note the OS, input source, key sequence
and observed order. Switching windows can itself end composition.

## Reproduce the automated checks

```sh
scratch="$HOME/Library/Developer/Xcode/DerivedData/UndoKit/ParagraphEditor"
swift test --package-path Examples/ParagraphEditor --scratch-path "$scratch"
swift test --package-path Examples/ParagraphEditor --scratch-path "$scratch" -c release
```

The [tests](Tests/ParagraphEditorTests/EditorTests.swift) drive two offscreen
windows using the public UndoKit module. They send synthetic key events through
AppKit and the installed text input context, perform a menu action, use a
private pasteboard, and control marked-text replacement directly. They also
exercise a stale revision, a refused edit, a callback aimed at the editor,
and a lost reply after saving a receipt. Reopening the document reconciles
the original edit. The saved-copy check closes the original before reopening
the copy as a continuation of that working document.

The size check changes the weight of one letter while growing a document
from 8 KiB to 4 MiB. Only the 1,024-unit paragraph occupies the text storage.
The test prints the observed input length and journal file size for every
document. The host rewrites its sample JSON file at settlement. That work
and loading the document are separate from capturing a draft.

The editor limits replacements before it copies text or records a live
inverse. Its live manager keeps up to 64 groups. A pasteboard provider can
still materialize its own data before the editor checks the byte count.
The session’s separate 64 KiB encoded payload limit applies after extraction.
These are sample choices. The app supports a single paragraph, ordinary
typing, deletion, plain-text paste and Bold. It is a focused example for
[issue #203](https://github.com/Folio-Suite/UndoKit/issues/203).

Automated events do not establish physical keyboard behavior or a particular
input method’s candidate-window behavior. Record those observations separately
from automated results in the PR, along with the exact tested revision.
