<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Where a simpler history schema could earn its keep

We inspected the closed 10,000-group, 2 KiB **seed** files from the pointer bake-off at `ec158d1`, before any measured Undo operations. These are exact SQLite page allocations from `dbstat`, including internal and overflow pages. The databases used 4 KiB pages. Numbers exclude the independent host document and sidecars. Each seed contains single-member accepted edits in one scope. [Three-way experiment](pointers.md)

| Allocated history data | Core Data with pointers | Git-inspired SQLite |
|---|---:|---:|
| Accepted Action rows and their indexes / immutable objects | 45.70 MiB | 44.69 MiB |
| Transaction and Group rows with their indexes / event rows with their command index | 6.36 MiB | 2.93 MiB |
| Everything else, including SQLite metadata and free pages | 0.18 MiB | 0.01 MiB |
| Entire closed database | **52.24 MiB** | **47.63 MiB** |

Core Data held 10,000 Transactions, 10,000 Undo Groups and 10,000 Actions, plus one Store and one Scope. Seven other entity tables were empty on this workload, including the prepared Member table. Finalization already removes Members when it materializes accepted Actions. The object store held 10,000 objects, 10,000 events and one reference row. Its scope is narrower than the shipping feature set. [Core Data finalization](../../UndoKit/Modules/Transactions/HistoryFinalization.swift) · [Object history](Sources/Bakeoff/ObjectHistory.swift)

## Three distinct opportunities

**Smallest schema cut.** Each Action stores the transaction key and kind a second time. The production path assigns these two Action fields during finalization. Inverse delivery and recovery plans select Actions by group and ordinal, and cleanup uses the Action's own key. Across the seed, the two copied strings account for **800,000 logical bytes (0.76 MiB)**. Both are derivable from the associated Group and scope under the existing key convention. Dropping these fields at the next versioned model change has a small behavioral surface. Physical file savings depend on SQLite page packing. [Record construction](../../UndoKit/Modules/Transactions/HistoryFinalization.swift) · [Inverse delivery](../../UndoKit/Modules/Transactions/HistoryDelivery.swift) · [Recovery-plan read](../../UndoKit/Modules/RetainedHistory/HistoryRecoveryPlanning.swift) · [Resource cleanup](../../UndoKit/Modules/RetainedHistory/HistoryConsolidationStorage.swift)

**Largest measured byte duplication.** The 20,000 forward and inverse slots contained 43,317,941 encoded payload bytes. For 9,999 adjacent edit pairs, the later inverse matched the earlier forward payload in **family, version, stored digest and every encoded byte**. The repeated bytes total **21,657,834 (20.65 MiB)**. UndoKit already computes SHA-256 over all three payload components. A shared immutable payload table would let Actions refer to the same encoded payload while retaining their own member IDs, order and direction. Content equality must be checked independently of adjacency. Measure the added lookup/index cost and collect shared payloads only after all pending deliveries, retained Actions and recovery protections release them. This is an opportunity for workloads with repeating snapshots. Independent command deltas may exhibit little reuse. The counted bytes are a duplication budget before indexing and allocation costs. This experiment supplies no reopen timing for payload sharing. [Payload hashing and verification](../../UndoKit/Modules/Storage/HistoryPayloadStorage.swift)

**Largest structural cut.** Prototype one durable operation record per Command, with optional pending members and accepted detail. A successfully finalized recording currently retains its Transaction and Group side by side. Their sequence, kind, member count, date, scope, and operation identity overlap. The group key and command ID matched for all 10,000 here. A single record could keep the retry fingerprint and outcome stage while exposing accepted group metadata only after finalization. Inverses need their own operation identity and a link to the original. Pruning or recording-off must leave enough identity to recognize an exact retry and validate receipt history after detailed Actions disappear. Preserve rejected, cancelled, and unresolved outcomes independently. The 6.36 MiB in the table above includes necessary indexes and distinct facts, so it is a footprint to investigate, not a savings estimate. [Preparation and retry](../../UndoKit/Modules/Transactions/HistoryDelivery.swift) · [Reconciliation](../../UndoKit/Modules/Transactions/HistoryReconciliation.swift) · [Retired receipts on pruning](../../UndoKit/Modules/RetainedHistory/HistoryConsolidationStorage.swift)

Checkpoints, retention holds, gap intervals, cross-store resource references and cleanup reservations express separate behaviors with different lifetimes. This all-accepted seed exercises none of them. Combining or retiring those features would require a product decision. A physical redesign still needs a tested migration from the 0.2.0 baseline. The existing module decisions separate coordination from storage and retained-history ownership, leaving freedom to change the representation behind those boundaries. [Transaction ownership](../../docs/adr/0001-transaction-module-ownership.md) · [Retained-history ownership](../../docs/adr/0002-retained-history-module-ownership.md) · [Compatibility baseline](../../UndoKit/UndoKit.docc/PreviewCompatibilityAndSupport.md)

## Reopen equivalence for any representation

| Durable state | Opening decision the representation must preserve |
|---|---|
| Finalized accepted, pruned accepted, recording-off accepted | Match every accepted identity for the requested scope and active generation. Refuse a missing required identity or an extra host identity. |
| Same field values, group count, sequence and final token, different earlier accepted Command | Refuse opening. The two forks can have the same final Command and still lead to different inverse effects. |
| Delivery started or unresolved | Its token may already be in the host. Allow the matching pending identity, then consult authoritative host outcome without redelivery. Missing host evidence can leave the session unresolved. |
| Acceptance observed, finalization pending | Require the accepted identity. Recover the stored outcome without applying the host change twice. |
| Prepared only, rejected, or cancelled | These states establish no accepted effect. A host claim of acceptance for such a token is extra evidence and must be refused. |
| Pristine versus explicitly generation-bound host | A pristine unbound host may return no set. A scope that requires generation binding cannot accept missing evidence. Scope and generation remain part of every token. |

Any summary-based fast path needs atomic maintenance alongside the host's accepted receipt and the store's matching durable state, or a fallback to the existing complete comparison. Scope, group counts and tips cannot substitute for the accepted identities. The shared-tip regression exercises the dangerous case directly. [Receipt validation](../../UndoKit/Modules/Storage/HistoryHostReceipts.swift) · [Shared final Command regression](../../Examples/DurableNotes/Tests/DurableNotesCoreTests/NotesSharedTipTests.swift) · [Scope and independent-copy opening tests](../../UndoKitTests/HistoryReceiptOpeningTests.swift)

For reproduction, open each closed seed with SQLite URI parameters `mode=ro&immutable=1`. The allocation query is `SELECT name, sum(pgsize) FROM dbstat GROUP BY name`. For the payload comparison, join Actions to their Group using `a.ZGROUP = g.Z_PK`, order by `g.ZSEQUENCE`, and compare each inverse tuple against the preceding forward tuple. These seeds contain exactly one member in each group.
