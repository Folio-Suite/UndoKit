<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Typed operation contracts

Ordinary editing uses a `HistoryOperation<Command>` declaration and a session-bound
`HistoryCommands<Command>` handle. The declaration binds the actual handler,
stable family, current Command and effect codecs, and canonical Intent
Fingerprint. Define it once during host setup. Editing code submits typed
values or atomic groups. Checkpoint-state encoding is a separate capability.

`HistoryOperationHandler` keeps delivery on its actor.
`MainActorHistoryOperationHandler` handles main-actor-owned data such as Cocoa
document models. The host owns validation, semantic no-ops, all-or-none group
effects, authoritative receipts, compensation, resource references and
restoration meaning. Commit the complete accepted effect and token-bound
receipt atomically. Return accepted effects in delivered member order.
Mixed-family work requires paired callbacks for whole-group atomic execution
and authoritative lookup by token. See
[Connect your own model](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md).

## Prepare a typed outcome

A handler can call `prepareEffects(_:context:)` with the complete group before
saving. The delivery context binds the handler, token, ordered member identities
and active store limit. Only the current callback can prepare effects. Both a
caller-created context and one retained from an earlier callback are refused.
The two directions have independent byte limits, including the codec envelopes.
Resource references have their own count and byte checks. A size or resource
refusal before any host change permits rejection. A codec can also throw.

The returned `HistoryPreparedEffects` holds an in-memory proposal. Preserve the
proposed values and save durable evidence with the change. Return its `outcome`
only after commit. Live acceptance uses the exact encoded group. Mixing prepared
members, substituting another token or returning incomplete evidence after a
possible commit leaves the operation unresolved. Lookup after reopening must
still establish an authoritative receipt for that token. A host that reconstructs
typed values from receipts must retain its matching codecs. Ordinary
`.accepted(effects)` remains supported and encodes those values during delivery.

See [the public host example](../UndoKit/UndoKit.docc/Integration/HostingYourModel.md#check-the-actual-encoded-effects)
and [typed previews](history-reconstruction.md#typed-effect-readers).

## Admission and stable intent

Ordinary Command values are transferable. A declaration's capture function
runs synchronously before encoding can suspend. Copy mutable reference content
there so the encoded group represents the submitted intent. Codecs and
fingerprint construction run on the registered handler's actor.

The session reserves FIFO position and generation before async encoding.
Capacity counts encoding reservations. Cancellation, closure and uncertainty
can finish a waiting request before its encoder completes. Handles bind the
actual registration, session epoch and History Generation. Reacquire them when
reopening a session or after the generation changes.

`HistorySubmissionResult` distinguishes unexecuted requests from unresolved work
whose effects may have reached the host. An uncertain operation stops further
delivery and waiting requests return as unexecuted. Recovery consults evidence
for the original identity. Submit still-needed changes as fresh intent after
recovery.

## Actor-local advanced access

For non-Sendable domain values, declare `HistoryLocalOperation<Handler>` and
obtain a `HistoryLocalCommands<Handler>` handle. Invoke submission on that exact
handler. The fingerprint and encoded bytes are captured synchronously on the
owning actor. The resulting Command enters the same session queue and is
checked against the bound History Generation at admission.

## Codecs and checkpoints

Each encoded Command or effect carries the family, schema version and codec
identity and settings. Delivery and inverse decoding require compatible values.
Keep those stable when reopening existing history. Unsupported representations
fail explicitly and their stored bytes are preserved.

Hosts encode coherent Historical States and interpret them using their
declared codecs, then use the session's advanced reading and retention
capabilities. Reading a retained state leaves live state in place. Restoration
is a new host-validated Command with explicit provenance.
See the [reconstruction guide](history-reconstruction.md).

A deliberately opaque integration uses `HistoryHost`, `HistoryStore` and
`HistoryEngine` directly. An application using a shared History Session uses
its advanced capability to perform lower-level operations through the same
owner. See the [shared session interface](session-interface-design.md).
