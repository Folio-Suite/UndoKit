<!--
SPDX-FileCopyrightText: 2026 the Folio Project
SPDX-License-Identifier: MIT
-->

# Versioned DocC site

UndoKit's DocC catalog, guides, and examples live in `UndoKit/UndoKit.docc`.
Follow [release preparation](release-preparation.md) to hand the matching
documentation asset to the website repository. Verify the [live guides](https://foliosuite.dev/documentation/undokit/)
after deployment. Only the website repository deploys public guides.

## Check the authored guides

The integration guides contain Swift snippets extracted directly into a generated
consumer by this check. Run both configurations after changing the examples:

```sh
ruby scripts/check-documentation-examples.rb --configuration Debug
ruby scripts/check-documentation-examples.rb --configuration Release
```

The Mac path compiles the AppKit/SwiftUI examples and executes the first-document
walkthrough, verifying persisted host state, receipts, Undo/Redo and reopen.
The iOS path compiles the UIKit/SwiftUI examples against the Simulator SDK; it does
not launch a simulator app or establish native-input acceptance. Use `--platform
macos` or `--platform ios-simulator` for a focused check. The generated package and
locked build caches live under the shared DerivedData root. Per-run summaries
retain source/diff and guide hashes, configuration, toolchain and actual checks.

DocC compilation separately checks symbol/article links and asset references.
For an editorial pass, add `OTHER_DOCC_FLAGS="--warnings-as-errors"` to the Xcode
`docbuild` invocation. Inspect the rendered landing page, platform guides and
diagrams at both narrow and normal widths. Keep generated Core Data declarations
separate from the supported integration story; do not edit generated code or the
installed Xcode templates merely to silence their diagnostics.

## Preview the rendered guides

Run the producer build from the selected checkout. It records the checkout's
full commit, whether the worktree was dirty, the exact Xcode/Swift toolchain, the
`xcodebuild docbuild` command, and a SHA-256 tree identity for the produced
`.doccarchive`.

```sh
ruby scripts/documentation/site.rb build \
  --source . \
  --derived-data "$HOME/Library/Developer/Xcode/DerivedData/UndoKit/Documentation" \
  --producer-output /tmp/UndoKit-docs-producer.json
```

For local review, build the static site under a development prefix. Use a
new output directory. The producer records changes in the working tree.

```sh
source_commit="$(git rev-parse HEAD)"
ruby scripts/documentation/site.rb stage \
  --archive "$HOME/Library/Developer/Xcode/DerivedData/UndoKit/Documentation/Build/Products/Debug/UndoKit.doccarchive" \
  --producer /tmp/UndoKit-docs-producer.json \
  --output "/tmp/undokit-docs-$source_commit" \
  --version 1.0.0 \
  --channel development \
  --base-path "/UndoKit/development/$source_commit/"
```

The candidate contains `manifest.json`, `producer.json`, the exact input
`archive/`, and generated `site/`. The manifest records the source identity,
channel, deployment prefix, toolchain and producer command, plus SHA-256 tree
hashes for the archive and final static bytes. The stage command verifies
navigation and local links against that version's deployed path, checks search
assets and direct-refresh targets, and adds a visible source/version label. The site
hash covers the final bytes after adjusting asset paths.

## Stage a release

Follow [release preparation](release-preparation.md#prepare-the-fixed-inputs)
to run the `stage` operation in the Versioned documentation workflow. Use
a clean checkout, the full candidate SHA and the release channel. The base
path for 1.0.0 is `/UndoKit/versions/1.0.0/`. Record the workflow run ID and
retain its artifact, producer, manifest and hashes alongside the binary.

Inspect the rendered examples and symbol links for the version being shipped.
Use the original staged bytes throughout qualification. If guidance changes,
create a new candidate. Keep published snapshots tied to their original API.

## Freeze the five release assets

Use the release tooling from reviewed `main`. Set `CANDIDATE` and
`MANIFEST_SHA256` from [candidate preparation](maintenance/candidate-preparation.md).
Use the sanitized `qualification.json` and its digest from the independent
[qualification summary](maintenance/qualification.md#review-the-result).
Choose a new `PACKAGE` directory outside the retained candidate.

```sh
ruby scripts/release/assets.rb freeze \
  --candidate "$CANDIDATE" --manifest-sha256 "$MANIFEST_SHA256" \
  --qualification "$QUALIFICATION" --qualification-sha256 "$QUALIFICATION_SHA256" \
  --output "$PACKAGE"
```

The command verifies the signed candidate and uses its retained
`inputs/documentation/` and original `manifest.json`. It needs no public
release or Actions download. The Actions transport can expire after 90 days.
Keep the local inputs and completed package in durable storage.

Review the names and hashes in `inventory.json`. Record its SHA-256 separately
with the approval evidence. Only the following five files in `assets/` belong
in the GitHub draft.

| File | Contents |
| --- | --- |
| `UndoKit-<version>-build<build>.xcframework.zip` | Original signed framework ZIP |
| `SHA256SUMS` | Original ZIP checksum sidecar |
| `UndoKit-<version>-manifest.json` | Original candidate manifest, byte for byte |
| `UndoKit-<version>-qualification.json` | Sanitized qualification report |
| `UndoKit-<version>-documentation.tar.gz` | Verified staged DocC artifact |

The documentation archive preserves `archive/`, `site/`, `producer.json` and
`manifest.json` at its root, including empty directories. Its compressed
bytes have their own digest. Freezing grants no approval to publish.

## Verify a retained package

Before uploading or resuming a draft, use the independently retained inventory
digest. Verification reads the frozen files without recreating them.

```sh
ruby scripts/release/assets.rb verify --package "$PACKAGE" \
  --inventory-sha256 "$INVENTORY_SHA256"
```

If verification fails, stop. Restore the exact bytes from a retained copy and
check them again. A fresh archive can have different compressed bytes even
when its contents match. A replacement package needs a fresh review and
explicit approval.

After [public installation](maintenance/public-install.md), send the
[verified handoff](maintenance/website-handoff.md) to the website maintainer.
Check both numbered and Latest routes after deployment. Follow
[publication and recovery](release-preparation.md#publish-the-approved-candidate)
for verification, corrections and withdrawal. The legacy producer Pages
operations are retired.
