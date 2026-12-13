<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# When UndoKit needs a private compiler target

Accepted on 2026-12-12.

Judge a module by the misuse it prevents, the rule it can verify through
its interface and the decisions its callers can stop making. Give it a
private compiler target when access control can enforce that separation.
Prefer an existing owner when a split would spread the same sequencing
obligations or mutable state across more callers.

## Application to 1.1

Keep public Swift types and a [single dynamic runtime](0004-independent-source-package.md)
in UndoKit. Add two private peers alongside
[UndoKitPersistence](0009-private-persistence.md).

- Only successful field binding grants a handle that can mutate a Draft
  Journal. Verify that a failed bind leaves the original bytes intact
  through close and reopen.
- The history integrity module owns manifest framing and binds compensation
  bytes to their Action and direction. Verify that exchanging intact Undo
  and Redo payloads together with their digests fails validation.

Keep writer lock mechanics in persistence, admission in the
[transaction coordinator](0001-transaction-module-ownership.md), and
retirement of Command detail in one scoped storage operation. The caller
saves the receipt, gap and deletion together with its other changes.

Use Swift access control to hide implementation details.
[Verify permitted imports](https://github.com/Folio-Suite/UndoKit/issues/129)
for both SwiftPM and Xcode during local review and in full hosted CI
under [ADR 0011](0011-release-focused-ci.md). Test each rule through the
interface that promises it, including recovery after failure.
