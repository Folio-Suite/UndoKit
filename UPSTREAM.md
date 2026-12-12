<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# UndoKit source and split history

UndoKit's implementation and design records were developed in the Folio
repository before the standalone repository was created. This repository
preserves that work and continues its development as an independent Swift
Package.

The initial package extraction was taken from Folio source commit
`5d252a9e791717f598ab3a30aa6fc530d9c0b984`. The split was merged while
preserving the independent repository's initial commit
`d3ebec289285af283fdcc5779711154f3d538966`. The subtree split commit is
`5e6437ada5574d72eb418c6805b029489fb7ea34`; the import merge commit is
`8a4cf4bc8b52ad85c0e31382466be03f64574231`.

Before its development in Folio, the original scaffold and design were imported
from `ctwelve/UndoKit` on 2026-09-27 at
`5ca57fd54f91ad754ca3d0d8398f67745a7b5be7`. That remote was deleted with the
maintainer's authorization after preservation. Its ten-commit Git bundle and
issue records remain in the design inventory; this is a new repository home,
not a restoration of that obsolete implementation.

The [preservation manifest](docs/imported-design/README.md) records the archived
issues, original Git bundle and checksums. The [imported research](https://github.com/Folio-Suite/UndoKit/tree/74005f8529a68d235c6bfc1592e3a70b29d1aa41/docs/research)
and [experimental implementations](https://github.com/Folio-Suite/UndoKit/tree/74005f8529a68d235c6bfc1592e3a70b29d1aa41/prototypes)
remain available at the last revision before the 1.0 documentation cleanup.
The historical storage comparison includes its raw measurements and build identities.

Use the [current architecture decisions](docs/README.md#work-on-the-framework)
for implementation guidance and [UndoKit Issues](https://github.com/Folio-Suite/UndoKit/issues) for new work.
