#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Build the pinned release and produce sealed migration inputs in a new directory."""

import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
REVISION = "8d3ab774379413e9f330ce198aa27cb91eb4b74b"
PROFILES = (
    "settled", "prepared", "cancelled", "deliveryStarted", "unresolved",
    "acceptancePending", "rejectionPending", "offPending", "offSettled",
)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def build_writer(scratch, writer):
    tag = scratch / "release"
    tag.mkdir()
    archive = subprocess.check_output(["git", "archive", REVISION], cwd=ROOT)
    subprocess.run(["tar", "xf", "-", "-C", tag], input=archive, check=True)

    command = ["swift", "build", "--package-path", tag, "--scratch-path", scratch / "build", "-c", "debug"]
    subprocess.run([*command, "--product", "UndoKit"], check=True)
    products = Path(subprocess.check_output([*command, "--show-bin-path"], text=True).strip())
    bundle = products / "UndoKit_UndoKit.bundle"
    (scratch / bundle.name).symlink_to(bundle, target_is_directory=True)
    sources = [
        tag / "UndoKitTests/PersistenceEvidenceHost.swift",
        ROOT / "UndoKitTests/PersistenceIntegration/Migration020Fixture.swift",
        ROOT / "scripts/migration" / writer,
    ]
    runner = scratch / Path(writer).stem
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-module-cache-path", scratch / "modules",
        "-I", products, "-L", products, "-Xlinker", "-rpath", "-Xlinker", products, "-lUndoKit",
        *sources, "-o", runner,
    ], check=True)
    provenance = {
        "tag": "0.2.0",
        "commit": REVISION,
        "writerSourcesSHA256": {source.name: sha(source.read_bytes()) for source in sources},
        "compiledModelSHA256": sha(next(bundle.rglob("*.mom")).read_bytes()),
        "writerLibrarySHA256": sha((products / "libUndoKit.dylib").read_bytes()),
        "profiles": {},
    }
    return runner, provenance


def capture(name, runner, scratch, directory):
    root = scratch / name
    phase = "prepared" if name == "cancelled" else name
    status = subprocess.run([runner, phase, root]).returncode
    if status != (0 if name in ("offSettled", "linear") else 75):
        raise RuntimeError(f"Published writer failed for {name}, status {status}")
    if name == "cancelled":
        subprocess.run([runner, "finish-prepared", root], check=True)

    originals = {
        str(path.relative_to(root)): path.read_bytes()
        for path in sorted(root.rglob("*")) if path.is_file()
    }
    if status == 75 and name != "cancelled" and not originals.get("History.sqlite-wal"):
        raise ValueError(f"Interrupted writer left no WAL for {name}")

    # A SQLite inspection can change the shared-memory index even with a read-only connection.
    inspected = shutil.copytree(root, scratch / (name + "-inspection"))
    with closing(sqlite3.connect(inspected / "History.sqlite")) as database:
        if database.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise ValueError(f"Released writer produced an unreadable fixture for {name}")
        stages = dict(database.execute("SELECT ZSTAGE, count(*) FROM ZHISTORYTRANSACTIONRECORD GROUP BY ZSTAGE"))

    frame = plistlib.dumps(originals, fmt=plistlib.FMT_BINARY)
    packed = subprocess.check_output(["compression_tool", "-encode", "-a", "lzfse"], input=frame)
    (directory / (name + ".lzfse")).write_bytes(packed)
    return {
        "originalsSHA256": {path: sha(data) for path, data in originals.items()},
        "stages": stages,
        "compressedSHA256": sha(packed),
        "writerExit": status,
    }


def generate(directory, linear):
    directory.mkdir(parents=True, exist_ok=True)
    if any(directory.iterdir()):
        raise ValueError("Use a new or empty fixture directory")
    revision = subprocess.check_output(["git", "rev-parse", "0.2.0^{commit}"], cwd=ROOT, text=True).strip()
    if revision != REVISION:
        raise ValueError("The local 0.2.0 tag does not resolve to the pinned release")
    with tempfile.TemporaryDirectory(prefix="undokit-published-writer-") as temporary:
        scratch = Path(temporary)
        # Keep the new writer and seal independent of the original interruption fixtures.
        writer = "Linear020Writer.swift" if linear else "Published020Writer.swift"
        manifest = "linear-provenance.json" if linear else "provenance.json"
        runner, provenance = build_writer(scratch, writer)
        profiles = ("linear",) if linear else PROFILES
        for name in profiles:
            provenance["profiles"][name] = capture(name, runner, scratch, directory)
        (directory / manifest).write_text(json.dumps(provenance, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--linear", action="store_true", help="Generate the closed history with both Undo and Redo")
    args = parser.parse_args()
    generate(args.destination, args.linear)
