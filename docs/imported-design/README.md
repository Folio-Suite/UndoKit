<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Preserved UndoKit design and repository history

The original `ctwelve/UndoKit` repository was retired on 2026-09-27.
[Source provenance](../../UPSTREAM.md) traces the import through Folio to
this independent project. Its [original research](https://github.com/Folio-Suite/UndoKit/tree/74005f8529a68d235c6bfc1592e3a70b29d1aa41/docs/research)
and [issue disposition](https://github.com/Folio-Suite/UndoKit/blob/74005f8529a68d235c6bfc1592e3a70b29d1aa41/docs/imported-design/README.md#original-issue-disposition)
remain available at a fixed revision.

## Verify the import

- [Git bundle](undokit-history.bundle) contains the original ten commits through
  `5ca57fd54f91ad754ca3d0d8398f67745a7b5be7`, including the MIT attribution.
- [Initial issue export](issues-2026-09-27.json) records the tracker at import.
- [Retirement snapshot](retirement-snapshot-2026-09-27.json) includes all 18 issues,
  comments, events and relationships before deletion.

Run `ruby scripts/maintenance/check.rb` from the repository root to verify
all three files against [their checksums](preservation-checksums.json).
Use `git bundle verify docs/imported-design/undokit-history.bundle` to check
the archive independently. Keep the original bytes and notices together.
