<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Verify a published installation

Run from reviewed UndoKit tooling on a Mac with a compatible Xcode selected.
Use the [frozen inventory](../documentation-site.md#freeze-the-five-release-assets)
from before publication and its SHA-256 from the approved record. Trust release
SSH signers through an independently maintained Git `allowedSignersFile`. The
file contains public keys authorized to sign UndoKit releases.
Keep the host details with the private receipt. Record the verifier revision,
the consumer configuration, the selected tools and the actual macOS host.

```sh
umask 077
set -e
{
  git rev-parse HEAD
  echo 'macOS Release SwiftPM source and XCFramework'
  ruby scripts/check-toolchain.rb
  sw_vers
  uname -m
} > "$INSTALL_RECEIPT.environment"
ruby scripts/release/public-install.rb \
  --inventory "$PACKAGE/inventory.json" \
  --inventory-sha256 "$INVENTORY_SHA256" \
  --allowed-signers "$TRUSTED_RELEASE_SIGNERS" > "$INSTALL_RECEIPT"
```

The verifier downloads all five assets from the public GitHub release. It
compares their bytes and GitHub digests with the retained inventory, verifies
the signed annotated tag and its source commit, checks the checksum sidecar,
and verifies the XCFramework's retained tree, strict Apple Distribution
signature, certificate fingerprint and secure timestamp. The documentation
archive and qualification record are checked against the retained manifest.
The verifier requires an immutable GitHub release. The historical 1.0.0
release predates this requirement.

Each run builds two separate release-configuration consumers with fresh
SwiftPM directories and independent History. The source consumer resolves the
exact version and checks its commit before building. The binary consumer uses
the downloaded XCFramework as a local binary target in a package with no source
dependencies. Both run a grouped edit, Undo, Redo, and reopen the durable host
state and History. Both check that the executable loaded one UndoKit runtime
from its own build products. These checks exercise the architecture and macOS
version of the runner. The release's qualification record describes broader
runtime coverage and limitations.

A successful exit produces one JSON receipt on stdout with the version, signed
tag object, source commit, five asset hashes, the DocC topic and index hashes
from the verified archive, release URL, observed GitHub Latest
version and `installation` set to `passed`. Keep the receipt and its SHA-256
for the website handoff. Treat a mismatch between observed and intended Latest
as a handoff failure. GitHub Latest can name a newer stable release when the
version under verification is an older maintenance patch. Open the public
release notes and check each link and the GitHub Latest redirect. Confirm
the destination and note any broken links with the receipt.

For 1.0.0, which predates the frozen inventory command, build a schema 1
inventory from an independently retained publication record. Use
`releaseVersion`, `frameworkBuildNumber`, `sourceCommit`, `candidateID`, and
an `assets` object mapping the five GitHub filenames to their approved hashes.
The `SHA256SUMS` hash can be derived from the approved ZIP hash followed by two
spaces, the approved ZIP filename and a single newline. Verify the other
hashes from the [publication evidence](https://github.com/Folio-Suite/UndoKit/issues/93#issuecomment-7647514406)
and [approved release identity](https://github.com/Folio-Suite/UndoKit/releases/tag/1.0.0).
Record the inventory digest independently before using the tool.

On failure the command exits nonzero and the receipt is empty. Follow the
[public release recovery procedure](../release-preparation.md#verify-the-public-release-and-handle-failures)
if the signed tag, approved hashes or installed behavior differs. The verifier
reads GitHub anonymously and uses temporary local workspaces. Its diagnostics
and receipt omit local paths, downloaded manifest contents and command output.

Run `ruby scripts/release/public-install_test.rb` for the isolated command-line
fixtures. They exercise trusted and untrusted tag signers, download mismatch,
strict signature failure, and the separate installation paths and receipt. The
fixtures simulate SwiftPM, code signing and the public HTTP transport. Run the
public command on the published release for real installation evidence.
