#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Kill a writer after the acceptance commit. Inspect the WAL-backed store and recover in a new process."""

import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
HOST = HERE.parents[1] / "UndoKitTests/PersistenceEvidenceHost.swift"
PROBE = HERE / "checks/AcceptedEffectsProbe.swift"
FIELDS = ("Z_PK", "Z_OPT", "ZORDINAL", "ZMEMBERID", "ZUNDOPAYLOAD", "ZREDOPAYLOAD",
          "ZUNDOFAMILY", "ZREDOFAMILY", "ZUNDOVERSION", "ZREDOVERSION", "ZUNDODIGEST", "ZREDODIGEST")


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def files(root):
    return {str(p.relative_to(root)): sha(p) for p in sorted(root.rglob("*")) if p.is_file()}


def build(products, root):
    root.mkdir()
    (root / "UndoKit_UndoKit.bundle").symlink_to(products / "UndoKit_UndoKit.bundle", target_is_directory=True)
    exe = root / "AcceptedEffectsProbe"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
                    "-module-cache-path", str(root.parent / "module-cache"), "-I", str(products),
                    "-L", str(products), "-Xlinker", "-rpath", "-Xlinker", str(products),
                    "-lUndoKit", str(HOST), str(PROBE), "-o", str(exe)], check=True)
    return exe


def execute(exe, phase, fixture, expected=0):
    result = subprocess.run([str(exe), phase, str(fixture)], capture_output=True, text=True)
    if result.returncode != expected:
        raise RuntimeError(f"{exe.parent.name} {phase}: expected {expected}, got {result.returncode}\n{result.stderr}")
    return result.returncode


def inspect(fixture):
    # Make a full disposable snapshot. Reading on-disk WAL may update a shared-memory sidecar.
    with tempfile.TemporaryDirectory(dir=fixture.parent) as tmp:
        snapshot = Path(tmp) / "snapshot"
        shutil.copytree(fixture, snapshot)
        with closing(sqlite3.connect(snapshot.joinpath("History.sqlite").as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("PRAGMA quick_check").fetchall() == [("ok",)]
            [(stage,)] = db.execute("SELECT ZSTAGE FROM ZHISTORYOPERATIONRECORD")
            result = {"stage": stage}
            for label, table in (("actions", "ZHISTORYACTIONRECORD"), ("inputs", "ZHISTORYMEMBERRECORD")):
                rows = db.execute(f"SELECT {', '.join(FIELDS)} FROM {table} ORDER BY ZORDINAL")
                result[label] = [dict(zip(FIELDS, (v.hex() if isinstance(v, bytes) else v for v in row))) for row in rows]
            return result


def assert_effects(rows):
    assert [(r["ZORDINAL"], r["ZMEMBERID"][-1]) for r in rows] == [(0, "2"), (1, "3")]
    assert [(bytes.fromhex(r["ZUNDOPAYLOAD"]), bytes.fromhex(r["ZREDOPAYLOAD"])) for r in rows] == [
        (b"0", b"4"), (b"4", b"7")]
    for row in rows:
        for role in ("ZUNDO", "ZREDO"):
            assert bytes.fromhex(row[role + "FAMILY"]) == b"persistence.set"
            assert row[role + "VERSION"] == 1 and len(row[role + "DIGEST"]) == 64


def check(layout, workers, root):
    fixture = root / (layout + "-history")
    fixture.mkdir()
    exe = workers[layout]
    status = execute(exe, "crash", fixture, 78)
    assert (fixture / "History.sqlite-wal").stat().st_size > 0
    before = inspect(fixture)
    assert before["stage"] == "acceptancePending" and len(before["inputs"]) == 2
    if layout == "inline":
        assert not before["actions"]
        assert_effects(before["inputs"])
    else:
        assert_effects(before["actions"])
        for row in before["inputs"]:
            assert all(row["Z" + role + field] is None for role in ("UNDO", "REDO")
                       for field in ("PAYLOAD", "FAMILY", "DIGEST"))
    incompatible = root / (layout + "-incompatible")
    shutil.copytree(fixture, incompatible)
    preserved = files(incompatible)
    other = workers["inline" if layout == "staged" else "staged"]
    execute(other, "refuse", incompatible)
    assert files(incompatible) == preserved

    host = fixture / "host-state.json"
    original_host = sha(host)
    execute(exe, "recover", fixture)
    assert sha(host) == original_host
    after = inspect(fixture)
    assert after["stage"] == "accepted" and after["inputs"] == []
    assert_effects(after["actions"])
    if layout == "staged":
        # Same identities, bytes, and Core Data optimistic locking versions.
        assert before["actions"] == after["actions"]
    execute(exe, "traverse", fixture)
    return {"crashExitStatus": status, "pending": before, "final": after, "wrongReaderPreservedFiles": preserved,
            "hostDigestBeforeAndAfterRecovery": original_host, "recoveryOutcomeLookups": 0,
            "recoveryDeliveries": 0, "totalDeliveriesAfterUndoRedo": 3}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inline-products", type=Path, required=True, help="inline Debug products directory")
    parser.add_argument("--staged-products", type=Path, required=True, help="staged Debug products directory")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    result = {"probeSHA256": sha(PROBE), "hostSHA256": sha(HOST), "driverSHA256": sha(Path(__file__)), "layouts": {}}
    with tempfile.TemporaryDirectory(prefix="undokit-staged-process-") as tmp:
        root = Path(tmp)
        products = {"inline": args.inline_products.resolve(), "staged": args.staged_products.resolve()}
        workers = {name: build(path, root / name) for name, path in products.items()}
        for layout, path in products.items():
            row = check(layout, workers, root)
            row["debugLibrarySHA256"] = sha(path / "libUndoKit.dylib")
            row["modelSHA256"] = files(path / "UndoKit_UndoKit.bundle")
            result["layouts"][layout] = row
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
