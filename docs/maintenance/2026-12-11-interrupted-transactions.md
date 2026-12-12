<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Reopening an interrupted Undo Group

[Issue 83](https://github.com/Folio-Suite/UndoKit/issues/83) uses a macOS
[XCTest child process](../../UndoKitTests/HistoryTransactionCrashTests.swift)
for each writer and reader. A two-member Command sets the value to 4 and then 7.
Each restart uses the same scope, working identity, host files and history URL.

| Writer exit | What a fresh reader must observe |
| --- | --- |
| 91, synchronously on the first context save after opening the scope | One pending operation and no published group. Opening cancels the preparation without a host lookup. An exact retry returns a usable failure and the host remains at zero. |
| 92, after atomic replacement of host state and receipt, before returning acceptance | Both effects are in the host receipt and neither is published. Withholding the outcome keeps the session suspended. Restoring it and reconciling publishes both Actions without a second delivery or any rewrite of host evidence. |
| Normal close after reconciliation | A further process observes one group, recovers the same token on retry, undoes through 4 to zero and redoes through 4 to 7. |

The first interruption depends on the preparation save coming first in the
isolated writer. The pending count, absence of lookup and retry result check
that ordering through the store and host. Neither interruption closes the store
or adds a shipping failure hook. The host uses atomic file replacement. These
checks cover process death, not power loss, storage hardware or mobile suspension.

Run `scripts/test-package.sh --filter HistoryTransactionCrashTests` on macOS
and repeat with `-c release`. Xcode 27.2 passed the full SwiftPM suites with
scale smoke enabled (210 Debug and 192 Release), including the released-writer
migration cases. The transaction and migration process tests also passed in
native Debug XCTest. The persisted format and the 0.2.0 fixtures are unchanged.
