<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Native routing contract

Native routing belongs to `HistoryAttachment` and the shared session's field
coordinator. See the ownership decision in
[ADR 0007](adr/0007-shared-native-history-coordination.md).

The attachment supplies the application's UndoManager. The operating system
maintains live typing Undo/Redo. AppKit forwards registrations for exact editor
and text storage targets to its live manager. UIKit uses its original live manager.
Unknown callbacks remain retained and block the affected integration until
explicit reconciliation.

One live transaction participates in a scope. Its stack owns the focused editor's
Undo/Redo even at the original value, and a focused scratch editor uses its own
stack. Semantic Commands, field settlement, and durable Undo/Redo share one
ordered queue. Rejection or uncertainty during settlement stops the dependent
request.

See [session lifetime and recovery](native-editing-session-contract.md),
[AppKit](appkit-history-binding.md) and [UIKit](uikit-history-binding.md) for the
current binding contracts and evidence boundaries.
