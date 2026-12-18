<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# One paragraph, two windows

Throwaway experiment for [UndoKit #200](https://github.com/Folio-Suite/UndoKit/issues/200), following [#162](https://github.com/Folio-Suite/UndoKit/issues/162#issuecomment-7825995820).

**Can the existing History Session order a rich edit across windows while capture stays local to the paragraph? Yes, when the host can isolate the paragraph and identify every live inverse it owns.** Window B can still display the committed text while A edits. Both windows respect the same pending transaction. At 4 MiB the journal for one changed letter was 3,238 bytes with a paragraph field and 11,196,270 bytes with a whole-document field.

**Recommendation.** Keep the experiment private. Try the same admission and capture path in a real host that already addresses paragraphs by stable identity. Require an immutable rich base, a host revision and explicit ownership of live Undo registrations. Keep the single queue and Draft Journal from [ADR 0007](../../docs/adr/0007-shared-native-history-coordination.md). Stop if the host must rescan the document, add another admission queue or infer ownership from a callback’s target. A general adapter for arbitrary text views remains unproven.

[Native trace and samples](trace.md) · [Download the offline walkthrough](walkthrough.html) and open it locally. The ten scenarios and free play illustrate the state model. The Swift probe produced the evidence.

## Where the boundary held

[Window.swift](Window.swift) asks the session’s native coordinator to admit the change **before** the host edits its own text storage. After the edit it publishes the rich value and marked-text state. Both offscreen AppKit windows attach to the same History Session. The host owns responder routing, formatting, validation, persistence, change counts and Save.

[Desk.swift](Desk.swift) registers field `p7`. [Paper.swift](Paper.swift) uses sorted-key JSON for the text and UTF-16 offsets of Bold and semantic emphasis. Base64 carries that value through the existing internal String interface. The field codec returns the raw JSON bytes to the journal. A replacement Command names the field and the base’s opaque revision. The host checks the revision again on delivery and atomically records the result and receipt together.

Routing mattered. In an exploratory run, returning the shared manager directly from the text view led ordinary typing to trip the unknown-registration barrier even with automatic Undo disabled. In the recorded runs the window supplies the shared manager. The view disables automatic Undo and routes live Undo and Redo to private snapshots registered solely by the host. Only that private stack is cleared at retirement. This uses internal access through `@testable import UndoKit` and changes no library code.

## What happened

| Run in the [trace](trace.md) | Observation |
| --- | --- |
| `live`, first `reopen` | A typed “!” and made the mixed-weight “Rain” bold. Two live Undos restored the base with Redo available, no journal and zero writes. Two Redos and settlement produced one effect and one durable Undo Group. Save refused the live edit, then published a coordinated copy. A fresh process could Undo and Redo from that copy. |
| `style`, second `reopen` | B settled a Bold-only edit. The string stayed “Rain” and semantic emphasis stayed on “i”. Reopening and durable Undo and Redo restored the respective weights. |
| `composeUndo`, `composeCommand` | With an older flag change in history, B’s request waited while A marked “ka”. B could neither edit nor Save. A finished “か”. The host saw flag → replace → Undo or flag → replace → flag. Undo left the older flag set. |
| `refuseUndo`, `refuseCommand` | Rejection left both followers unexecuted with `prerequisiteRejected`. Further requests could not bypass the draft. The earlier group and host flag survived. Every refused Save reported zero host and history copies. |
| `stale` | Changing only the opaque revision caused `identityConflict` with no host effect, even though the value still matched. |
| `before` → `retry` | Immediate process exit before preparation left an unprepared rich proposal. A fresh process restored it for a decision. B’s Save, Undo and typed Command were blocked. Explicit retry wrote exactly once. |
| `after` → `retry` | Exit after the atomic host write and before reply left the exact prepared Command. Reopening matched its identity to the receipt. B’s three requests were blocked pending a decision. Explicit retry left the host file byte-for-byte unchanged, with one effect and one group. Save then succeeded. |
| `unknown` | Unrelated callbacks targeted the live editor itself and a foreign object. Both retained their witnesses through blocking and detachment. The host certified these two inert registrations explicitly. Reconciliation released both without invoking either. |

### Size and write failures

The experiment caps **each encoded value** at 4,096 JSON bytes. With the small base, a 4,096-byte proposal produced a 5,918-byte journal. At 4,097 bytes the session blocked on capacity. In a separate run an unwritable scratch directory caused a storage failure for a 41-byte proposal. In both cases the prior journal stayed byte-identical through B’s Save, Undo and typed Command attempts. The host saw zero effects. Both runs ended with explicit discard.

The check happens during encoding after the in-memory edit. An oversized paste could still allocate a large temporary value. Hosts need their own input and live-history memory bounds.

## Cost of changing one letter’s weight

[Measure.swift](Measure.swift) builds a pre-indexed ASCII document. The bounded path gives the editor just `pages[7]`, a fixed 1 KiB paragraph with its own storage. Extraction enumerates that storage’s full 1,024 UTF-16 units and has no reference to surrounding paragraphs. The control joins all paragraphs, shifts the same attribute offsets and uses an 8 MiB value limit. Its extraction visits the full document. Each row reports the clean run.

| Document | Paragraph / whole units read | Paragraph / whole proposal bytes | Paragraph / whole journal bytes | Paragraph / whole median ms |
| --- | ---: | ---: | ---: | ---: |
| 8 KiB | 1,024 / 8,192 | 1,066 / 8,253 | 3,238 / 22,402 | 0.270 / 0.504 |
| 128 KiB | 1,024 / 131,072 | 1,066 / 131,253 | 3,238 / 350,402 | 0.310 / 4.241 |
| 1 MiB | 1,024 / 1,048,576 | 1,066 / 1,049,653 | 3,238 / 2,799,470 | 0.283 / 31.017 |
| 4 MiB | 1,024 / 4,194,304 | 1,066 / 4,198,453 | 3,238 / 11,196,270 | 0.245 / 116.700 |

Each median covers seven synchronous captures of the same outstanding edit. The clock includes extracting attributes and text, encoding, coordinator handling and writing the journal. It excludes indexing, attaching, selecting, mutating, creating inverses, layout, settlement, rewriting host receipts and Save. The paragraph base was 1,064 bytes. The [raw samples](trace.md) include both runs. Timings varied between runs. The input lengths and byte counts held steady.

## Reproduce

Use [probe revision 59c954e](https://github.com/Folio-Suite/UndoKit/commit/59c954ed56567034087afcbfbe6d9dea1bc7e6b3) on [UndoKit 6cf86e0](https://github.com/Folio-Suite/UndoKit/commit/6cf86e01630d76cec3ad5198850ac6c865af810b). Run from the repository root on macOS in a graphical login session.

```sh
export PROBE_BUILD="$(mktemp -d)"
prototypes/200-rich-drafts/run.sh
prototypes/200-rich-drafts/run.sh
```

[run.sh](run.sh) builds UndoKit with testing enabled and compiles [Probe.swift](Probe.swift) and its helpers in Swift 6 mode. Each run uses disposable stores and removes them on exit. The build cache stays in `PROBE_BUILD`. Both runs exited successfully. After ignoring generated IDs and timing samples all 240 output lines agreed. The clean build warned about unused public imports in generated Core Data code.

One arm64 Mac ran macOS 27.2.1 (26B131), Xcode 27.3 (27C47) and Swift 6.4.4. The repository pins Xcode 27.2 and Swift 6.4.2. The offline model completed all ten scenarios in WebKit and fit at 390 and 1,024 points.

**Limits.** The probe drove AppKit insertion, attributes, marked-text replacement and responder methods programmatically. Physical keyboard input, real input methods, menus, the font panel, paste, drag, selection fidelity, system typing coalescence, custom storage and human window switching remain untested. Process exit exercises reopen and receipts, without simulating power loss. Cross-paragraph edits, embedded attachments, a public API and release qualification remain separate decisions.
