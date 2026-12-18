#!/bin/sh
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")/../.."
here=prototypes/162-appkit
scratch=${PROBE_BUILD:-"$HOME/Library/Developer/Xcode/DerivedData/UndoKit/Prototype162"}
swift build --product UndoKit --scratch-path "$scratch" >&2
lib=$(swift build --scratch-path "$scratch" --show-bin-path)
xcrun swiftc -swift-version 6 -parse-as-library -I "$lib" -I "$lib/Modules" -L "$lib" -lUndoKit \
    -Xlinker -rpath -Xlinker "$lib" "$here"/*.swift -o "$lib/Probe162"
"$lib/Probe162"
xcrun swiftc -O -swift-version 6 -parse-as-library -package-name Probe162 \
    UndoKitDraftJournals/*.swift "$here/Ink.swift" "$here/journal/Journal.swift" -o "$lib/Journal162"
root=$(mktemp -d "$scratch/PROTOTYPE-wipe-me.XXXXXX")
trap 'rmdir "$root"/*/* "$root"/* "$root" 2>/dev/null || true' EXIT
"$lib/Journal162" leave "$root"
"$lib/Journal162" read "$root"
"$lib/Journal162" size "$root"
