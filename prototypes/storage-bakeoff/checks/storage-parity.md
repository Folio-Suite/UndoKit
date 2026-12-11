<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Storage recovery comparison

Both engines run the same two-member command and the same independent host. The host commits document value and receipts together in an atomic JSON replacement. It checks the actual file immediately before committing. This fixture exercises the receipt contract and a competing save at that boundary. It does not simulate CloudKit delivery or measure network transfers.

Build the staged Core Data Debug library using the ordered overlays under `qualification.source.staged` in [the staged experiment record](../staged-actions-measurements.json). Run the experiment on macOS with an Xcode toolchain.

```sh
python3 prototypes/storage-bakeoff/checks/storage_parity.py \
  --staged-products /path/to/staged-debug/out/Products/Debug \
  --published-pending /path/to/untouched-0.2.0-pending-fixture \
  --output /tmp/storage-parity.json
```

The optional published fixture is a copy of an actual `0.2.0` writer's database, WAL, SHM, owner and host files after its accepted-evidence save. [The staged experiment](../staged-actions.md) records how to compile the tag-specific writer and generate it. The driver always creates fresh pending databases for both experimental formats and tries each reader against the other. SHA-256 comparisons include the entire original file set.

Each executable phase starts a fresh process. Exit codes 77 and 78 interrupt the writer after the host document commit and after UndoKit's accepted evidence commit, respectively. A second writer also tries to open while the first is paused inside host delivery. Each row in the output records host deliveries independently from authoritative outcome lookups. The fixtures check the following outcomes.

- Accepted groups contain both members in order, including their exact family-name bytes, versions, payload values and referenced resources. Held and still-eligible groups survive pruning while retired commands retain exact receipts.
- A host-only commit requires an authoritative outcome to finish. A committed local effect group can finish with receipt identities alone. Rejected, unresolved and Recording Off paths remain distinguishable on reopen.
- Damaged pending effects stay unpublished across repeated opens. A retention query can preserve the resource set or fail closed. Published corruption probes ask for a real Undo and record the resulting document, members, additional receipts and host deliveries.
- A changed interior receipt with an equal tip, a missing receipt, and an extra receipt all refuse admission without changing the source. A remote document arriving inside delivery survives the local save attempt. Replacing it with the original local document still requires an authoritative outcome to resolve the interrupted command.
- Each canonical writer can reopen and traverse its own interrupted fixture. The two experimental formats and the existing published format are distinguished on copies. The test exercises refusal and preservation, not migration.

[The raw results](storage-parity-results.json) contain both runs, their complete source hashes, and the reference test suite counts. The corrected comparator adds only [the retained-group read guard](../core-data-retained-group-check.patch) after the staged overlays.

The full driver returns a nonzero status for any unsafe post-publication outcome, after saving the evidence. The frozen staged comparator accepts partial or misordered inverse operations after targeted damage to published Action rows. To reproduce only those faults or test a separately corrected Core Data overlay, select its own Debug library and run the following command.

```sh
python3 prototypes/storage-bakeoff/checks/storage_parity.py \
  --staged-products /path/to/corrected-debug/out/Products/Debug \
  --layout staged --published-corruption-only --output /tmp/committed-corruption.json
```

The corruption cases model missing rows, unintended changes to structural fields and damaged payloads. They do not establish protection against a writer that consistently forges every integrity field or rewrites the host receipts.
