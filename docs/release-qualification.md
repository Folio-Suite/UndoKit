<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Release qualification

Use the same candidate for history recovery, platform behavior, production
scale and distribution checks. [ADR 0008](adr/0008-os-behavioral-qualification.md)
and [the approved amendment](https://github.com/Folio-Suite/UndoKit/issues/57)
distinguish architecture coverage from operating system behavior. Keep measured
results and policy exceptions separate.

Use the [qualification command](maintenance/qualification.md) to run repeatable
checks, record manual evidence and review outstanding requirements. Keep private
logs with the candidate and review the sanitized report before sharing it.

## Architecture acceptance

Under the current high-level Swift/Cocoa and Core Data constraints, clean local/CI
builds covering the declared architectures, inspected artifacts and independent
consumers are sufficient architecture acceptance evidence. Dedicated Intel Mac
and Intel simulator execution are waived. Record this as maintainer policy
acceptance, not an Intel runtime pass. A green CI status without the relevant
builds does not establish architecture coverage.

The matrix remains macOS 14 arm64/x86_64, iOS/iPadOS 17 device arm64 and separate
simulator arm64/x86_64 products. Use the candidate’s recorded toolchain, Swift 6,
complete concurrency checking and existing compiler/ABI limits. Inspect every
required variant, interface, resource, deployment declaration and per-architecture
binary/dSYM UUID pairing.

## OS and behavioral execution

Run the applicable production suite on the declared floor and selected current
macOS and iOS/iPadOS runtimes. CI runners, simulators, VMs or hardware may provide
that execution; record exact OS/build and toolchain versions and cover iPhone/iPad
native differences where relevant. Missing OS execution remains open. Record
the available runtimes and any behavior that still needs a physical device.

Exercise production APIs with durable host state and
authoritative receipts, installed independent consumers, and source-bound
artifact/documentation checks. Retain Debug/Release coverage where applicable;
Debug-only failure injection does not become a Release requirement. Retain:

- History Transaction/Undo Group atomicity, retained-history reconstruction,
  retention safety, unsupported-store refusal and preserved originals.
- Production-boundary failures, recovery/reconciliation, correct Suspension,
  and no partial groups or duplicate host effects.
- Package/native/binary consumers, shared macOS installation, bundled resources,
  close/reopen and one runtime per process.
- Native Undo/Redo, text grouping/marked text, focus, pending/rejection,
  window/scene isolation and applicable lifecycle/storage/file-protection behavior.

Portable behavior need not be multiplied by every CPU and packaging combination.
Compilation cannot replace these behavioral observations.

## Physical questions and scale

Require hardware for a specific unresolved behavior that available simulation,
virtualization or runners cannot adequately answer. Record the question, why
hardware is necessary, intended evidence and result/limitation. A required
physical file-protection or input interaction remains blocking until demonstrated
or explicitly revised by the maintainer. Waiving a device inventory does not
waive the behavior itself.

Keep the production 10,000-group Mac/iOS fixtures, independent expected-state
checks, three deterministic repetitions and ten fresh-process reopen measurements.
Appropriate simulation/virtualization may establish portable correctness when
the complete fixture executes with suitable predeclared resource budgets.
Report latency, memory and storage in the measured environment without inferring
physical-device performance. Numerical timing targets and larger workloads remain
advisory; controlled resource refusal and ordinary responsiveness remain mandatory.

The [scale protocol](production-scale.md) describes current runners. Its physical
checker still requires physical evidence. Simulator smoke remains a smoke result;
the simulator-full runner can qualify the complete portable fixture for review,
without establishing physical behavior or performance. This policy changes no
historical result.

## Evidence and candidate identity

Distinguish architecture build acceptance, actual behavioral execution, maintainer
waivers, missing evidence and advisory measurements. Bind results to exact
source/candidate, manifest/ZIP hashes, route, configuration, toolchain and
environment. Historical prototypes do not qualify current production behavior.

Signing, archive/export/launch, useful symbolication, compiled examples,
DocC/link/license checks, hosted documentation and exact candidate approval remain
separate gates. The [macOS interruption tests](../UndoKitTests/PersistenceIntegration/HistoryTransactionCrashTests.swift)
exercise specific process exits during preparation and after host acceptance.
Record them on the selected revision. Power loss, mobile suspension and other
interruption points require their own evidence. Publication requires separate
approval.

Keep candidate bytes/manifests unchanged. Qualification-relevant source or release
documentation changes require a new candidate identity and applicable requalification.
A separate readiness record may reference the amended policy; it must not rewrite
old evidence or an immutable candidate.

## Installed-history compatibility evidence

For each release, open supported earlier histories with the exact candidate.
Use disposable copies and verify the originals after successful and refused
upgrades. Keep the four [installed 0.2.0 histories](../UndoKitTests/Fixtures/baseline-0.2.0)
separate from the ten [migration and recovery cases](../scripts/migration/README.md).

Run a synthetic edit, grouped Undo/Redo and reopen with the installed candidate.
If existing fixtures cover the same format and behavior, note that briefly
and reuse them. For a new format or behavior, capture a representative
history and its matching host state. Before approval, verify replay and
review the proposed fixture. Land it with an ordinary regression test in a
follow-up change once the release ships so the candidate stays immutable.

Keep only the bytes needed for replay and a public manifest identifying the
release, source, binary, installation route, writer procedure and SHA-256
hashes of the archive and its contents. Verify hashes before opening copies.
Inspect decoded payloads, SQLite metadata and sidecars for private data.
Exclude real documents, machine paths and raw reports. Discard temporary
fixture evidence after verification. If an input contains private data,
rerun the synthetic scenario in a clean environment and review it again.

## Future releases

Clean declared-architecture builds plus applicable OS behavioral/native tests
are the default while these constraints hold. Reassess before work below Swift,
CPU-specific/low-level optimizations or cross-process binary formats, and
substantial storage, recovery or platform-lifecycle changes even in Swift.
Record the risk and resulting coverage decision.
