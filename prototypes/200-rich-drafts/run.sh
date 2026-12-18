#!/bin/sh
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT
# Disposable experiment for #200. No production target or external application data.
set -eu
cd "$(dirname "$0")/../.."
here=prototypes/200-rich-drafts
scratch=${PROBE_BUILD:-"$HOME/Library/Developer/Xcode/DerivedData/UndoKit/Prototype200"}
swift build --product UndoKit --scratch-path "$scratch" -Xswiftc -enable-testing >&2
lib=$(swift build --show-bin-path --scratch-path "$scratch")
xcrun swiftc -swift-version 6 -parse-as-library -I "$lib" -I "$lib/Modules" -L "$lib" -lUndoKit \
    -Xlinker -rpath -Xlinker "$lib" "$here"/*.swift -o "$lib/Probe200"
temp=$(mktemp -d "$scratch/PROTOTYPE-wipe-me.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT
run() {
    mkdir -p "$temp/$1"
    "$lib/Probe200" "$temp/$1" "$2"
}
run live live
run live/saved reopen
run style style
run style reopen
for action in composeUndo composeCommand refuseUndo refuseCommand stale; do
    run "$action" "$action"
done
for interruption in before after; do
    run "$interruption" "$interruption"
    run "$interruption" retry
done
for action in unknown oversize writeFailure measure; do
    run "$action" "$action"
done
