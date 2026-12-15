<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Historical reconstruction

`Interface/Advanced/RetainedHistory/HistoryReconstruction.swift` defines handles and lightweight records.
`Interface/Advanced/RetainedHistory/HistoryReading.swift` exposes bounded reads, coherent identity and
host-resolved native labels. Their implementation and temporary plan protection
live together in `Modules/RetainedHistory/`.

## Host responsibility

A host opts into `.acceptedEffects` only if its accepted Undo and Redo payloads
can reconstruct complete state transitions. UndoKit cannot verify that semantic
promise. Hosts needing other reconstruction evidence should supply complete
checkpoint snapshots. Capture a coherent domain baseline before asking for a
`.current` plan; do not interleave an unrelated domain change with that capture.

Plans traverse accepted transitions chronologically, including accepted Undo and
Redo operations. This preserves displaced continuations without guessing at
payload meaning. A reverse plan visits newest groups first and applies members in
reverse ordinal order. A checkpoint-source plan visits groups and members forward.
A checkpoint target uses that checkpoint as its complete baseline and needs no
transition reads.

## Typed effect readers

Use `handler.recoveryEffect(_:groupID:ordinal:from:)` with the open session's
advanced reader for a single member. UndoKit checks the plan and the stored
member's integrity through the normal material read. It resolves the family
in that session and verifies the handler, effect version, codec identifier
and settings before decoding on the handler's actor. Reacquire the correct
handler at reopen. A codec or representation mismatch fails the typed read.
Preserve the evidence and supply a compatible reader before retrying.

The member ID and ordinal stay attached to the directional value. Non-Sendable
values remain on the owning actor. The host applies them to isolated state
in traversal order and validates the result. Mixed-family hosts that store
their own opaque formats can continue to read raw material.

## Bounded read loop

1. Create a plan with `beginRecoveryPlan(from:to:using:)`.
2. For a checkpoint source, fetch `recoveryCheckpoint(_:)`.
3. Fetch `recoveryPage(_:after:limit:)`, then each step's individual
   `recoveryMaterial(_:groupID:ordinal:)`. Continue with `nextCursor` until nil.
4. Reconstruct and validate an isolated host state. No history read invokes the
   host's command delivery or moves the live Undo position.
5. Release the plan, including on failure. Explicit cancellation and closing the
   scope invalidate the handle; a cancelled task's next read also releases it.
6. If the user adopts the result, submit a new host command with
   `restorationOrigin`. That command remains undoable back to the displaced state.

A plan records scope, generation and committed version and fixes its sequence
bounds. Later accepted commands cannot extend it. The engine limits concurrent
plans and protects their material during their session lifetime. Missing targets,
explicit retained gaps, or missing/corrupt payloads refuse reconstruction.
Persisted predecessor sequences and source anchors detect missing interior or
latest transitions; checkpoint and rejected-request sequence gaps remain valid.

## Presentation

Attach an optional opaque `presentation` payload to a submitted command (at most
4 KiB). Fetch it by group identity without reconstruction. The host decodes it;
UndoKit does not interpret labels, thumbnails or domain identifiers.
`nativeActionNames(resolve:)` returns host-resolved names and the matching native
availability snapshot in one actor turn. `readIdentity()` identifies a committed
scope view independently of the native availability version.

For the ordinary session/attachment route, install
`session.setNativeActionNameResolver { payload in ... }`. Decode the host-owned
payload and return a localized action name. The supplied native UndoManager and
the AppKit/UIKit bindings publish names with matching availability, including
name-only changes. Missing metadata, nil results and resolver errors use the
native generic label. Passing nil removes the resolver. Install it again after
reopening or when the host's language changes. The resolver runs synchronously on
the main actor: keep it short, do not mutate the session, and capture owners weakly.
Focused local/live text retains its own native names and empty-stack isolation.
Native callbacks initiate asynchronous semantic work; await
`session.waitForNativeOperations()` when completion must be observed.

## Verification and scale

The ordinary tests cover divergent reconstruction, restoration followed by Undo,
checkpoint baselines, paging, metadata, missing targets, cancellation and plan
lifetime. Retention adds tests for explicit gaps and active-plan preservation.

For current measurements, follow the [production scale protocol](production-scale.md).
The Mac runner uses a durable host and checks reopen in fresh processes. The
bounded 100-group package test checks reopen in the same process. Enable it
locally with `UNDOKIT_SCALE_SMOKE=1`. [Full hosted CI](testing.md#ci-decisions)
also runs it in both configurations. The 10,000-group workload requires
separate qualification.
