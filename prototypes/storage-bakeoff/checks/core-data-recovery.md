<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Core Data recovery qualification

The [raw record](core-data-recovery-results.json) contains the observed host deliveries, exact receipts, original-file digests, source and model hashes, pre- and post-interruption rows, and package results for each layout. The selected prototype includes the compact prepared manifest, indexed resource ownership, removal of the unused resource UUID, and the retained-member check used by both Undo/Redo and historical reconstruction.

A two-member edit takes the independent host from 0 to 4 to 7. A subprocess exits after preparation, after the host saves its document and receipts, or after UndoKit durably saves the accepted evidence. Fresh processes reopen with full host outcomes available or with receipt identities alone. Recording Off is interrupted separately. The probes also exercise exact and conflicting retries after pruning, rejection, unknown results, a competing save, a concurrent writer, foreign-scope pruning, and paged reference counts across resource stores. On an independent store, a required object has two owners before the foreign edits, seven after the edits, and four after pruning. Resource cleanup remains fenced while an acceptance is pending.

The old guarded comparator reproduced five additional faults. Two permutations of otherwise valid payload-and-digest tuples could publish a damaged pending group. The same two permutations and substitution of an unrelated but well-formed member UUID could reach the host after publication. The strengthened comparator and selected layout refused all five. Removing, truncating, extending, or transplanting a manifest from another generation also kept the affected group unpublished. No new host delivery was needed to recover intact accepted evidence.

The historical-material regression exercises both forward reconstruction from a checkpoint and reverse reconstruction from the current document. It changes a member ID, duplicates an ordinal, changes the owner key or Action kind, or deletes the requested Action. Before the additional guard, the first four faults returned material in both directions. A missing row already raised an error. After the guard, every case reports corrupt history before returning material. The host document and receipts remain untouched.

For each arm, archive the source base and apply its ordered overlays from `qualification.sources` in the raw record. Build the local Swift package and opt in to its scale fixture. The selected arm has one additional retained-material regression in both configurations.

```sh
UNDOKIT_SCALE_SMOKE=1 swift test --package-path "$SOURCE" --scratch-path "$DEBUG_BUILD" -c debug
UNDOKIT_SCALE_SMOKE=1 swift test --package-path "$SOURCE" --scratch-path "$RELEASE_BUILD" -c release
swift test --package-path "$SOURCE/Examples/DurableNotes" --scratch-path "$NOTES_BUILD" -c release
```

Pass the resulting Debug product directories to the process driver. To include the genuine `0.2.0` pending fixture, use the published-tag writer described in [the staged experiment](../staged-actions.md). For the interoperability tests, all arms must be passed in the same invocation. The driver reads persisted entity-version hashes to distinguish a compatible index-only change from an incompatible schema. It proves either whole-group recovery on a copy or refusal preserving every byte of the original file set.

```sh
python3 prototypes/storage-bakeoff/checks/core_data_recovery.py \
  --arm previouslyGuarded members "$OLD_DEBUG_PRODUCTS" \
  --arm bound members "$BOUND_DEBUG_PRODUCTS" \
  --arm combined manifest "$COMBINED_DEBUG_PRODUCTS" \
  --arm finalLean manifest "$LEAN_DEBUG_PRODUCTS" \
  --published-pending "$PUBLISHED_PENDING" --output /tmp/core-data-recovery.json
```

The driver writes the complete record before returning a failure status for the historical comparator's unsafe cases. A run limited to the selected layout should exit successfully. The historical-material correction layers [the implementation overlay](../core-data-recovery-material-check.patch) and [the regression test](../recovery-material-checks.patch) onto both the bound-member comparator and the lean candidate. Apply only the test overlay to reproduce the earlier failure. Run the focused test with `swift test --filter testRecoveryMaterialValidatesTheRequestedMemberInBothDirections`.

These tests exercise local persistence, exact receipt pairing, original preservation and the host's final save check. They establish neither a migration of older stores nor a live iCloud transfer measurement.
