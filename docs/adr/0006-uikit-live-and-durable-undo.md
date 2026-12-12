<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Separate UIKit live editing Undo from durable groups

Accepted by the maintainer on 2026-10-12. UIKit durable editors use an editing
transaction as the persisted Undo Group: editing end or a move to another bound
editor, an explicit commit or semantic action, or semantic Undo settles the
transaction; pauses and punctuation alone do not divide it. Native controls
should retain their finer live-editing Undo for immediate use where supported,
without requiring those micro-edits to be serialized or recreated after reopen.

The framework owns binding lifecycle, draft journaling, admission, settlement,
recovery and cleanup. Hosts supply domain meaning, authoritative outcomes,
draft mapping and application presentation policy. Marked-text composition
must be allowed to finish before settlement. A durable Undo of an unsettled
draft accepts that draft before reversing its group. Rejection or uncertainty
stops that invocation.

The historical iPadOS 26.5 probe established that keyboard assistant Undo/Redo
reaches a supplied manager, while typing records its live operations in the
original manager. The getter-only adapter exposes the original manager and
returns a facade that routes open-transaction Undo/Redo to it. This preserves
live Redo at the original value and keeps selection, marked text, and native
command presentation with UIKit. Persisted groups follow the framework's
[native-routing contract](../native-routing-contract.md).

The probe covered live routing using a synchronous counter. The installed
[UIKit example](../../Examples/DurableNotes/UIKit/README.md) exercises
durable acceptance and recovery in the current binding. The design retires
known local work after authoritative acceptance and retains unknown callbacks
for host review.

The current UIKit binding requests settlement on entry to a different bound
editor, explicit commit, or semantic work. Editing end alone can leave an open
draft. Hosts that require a standalone editing-end commit can use the explicit
settlement API. See the [UIKit binding guide](../uikit-history-binding.md).

## AppKit extension

The maintainer explicitly authorized the same live/durable distinction for
AppKit in [issue #40](https://github.com/Folio-Suite/UndoKit/issues/40).
Standard `NSTextView` keeps fine native Undo/Redo, including Redo at the original
baseline. An explicit commit, actual editing end/focus transfer, or host semantic
action settles one coarse durable editing transaction; native event-group closure,
pauses, punctuation, stack exhaustion and equal draft values do not settle it.
Explicit durable Undo first accepts that transaction and then reverses its group;
rejection, uncertainty or failed authoritative refresh stops the invocation.

The supported getter-only `NativeHistoryAppKitTextView` exposes an Undo facade.
AppKit registers text operations directly through that manager, so the binding
uses a dedicated live manager rather than UIKit's original-manager routing.
Only registrations targeting the exact bound editor or its public `textStorage`
are recognized live work. Other registrations enter the shared session's retained
evidence barrier; ordinary acceptance or disconnection never clears them.
Hosts must not register unrelated operations against the bound editor/text storage.
The adapter supplies standard `undo:`/`redo:` responder actions and validation;
it does not replace native input or install keyboard shortcuts.

[AppKit binding guidance](../appkit-history-binding.md) records lifecycle,
recovery and the separate method/native/human-interaction evidence boundaries.
This extension adds no persisted schema, private API or typing-stack serialization.
