#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare two actual production trees using identical Core Data workload code."""

import argparse
import json
import platform
import plistlib
import re
import shutil
import sqlite3
import subprocess
import tempfile
from argparse import Namespace
from datetime import datetime, timezone
from pathlib import Path

import payload_io
import run


REVISIONS = {"V1": "8b1a8733afa9fd8af67a245e973e11d6807893da",
             "V2": "55e88c1f2baffcd80e5076ae279579dc7f10199e"}
DEPTHS = (10000, 1000)
FIELD_BYTES = 2048
WORKER = "prototypes/storage-bakeoff"
SETTINGS = Namespace(repeats=6, reopens=3, edits=32, orders=(("V1", "V2"), ("V2", "V1")))
INDEXES = {
    "Z_HistoryOperationRecord_operationReceipts": ["ZSCOPEKEY", "ZSEQUENCE", "ZGENERATIONID", "ZCOMMANDID", "ZSTAGE"],
    "Z_HistoryResourceRecord_resourceObject": ["ZSTOREID", "ZOBJECTKEY", "ZVERSIONKEY"],
    "Z_HistoryResourceRecord_resourceOwner": ["ZOWNERTYPE", "ZOWNERKEY"],
}


def git(*args):
    return subprocess.check_output(["git", "-C", run.REPO, *args], text=True).strip()


def build_workers(root):
    workers = {}
    for name, revision in REVISIONS.items():
        source = root / name / "UndoKit"
        source.mkdir(parents=True)
        with tempfile.TemporaryFile() as archive:
            subprocess.run(["git", "-C", run.REPO, "archive", revision, "Package.swift", "UndoKit", "UndoKitTests",
                            "scripts/scale/Workload", "scripts/scale/Probe", f"{WORKER}/Package.swift",
                            f"{WORKER}/Sources"], stdout=archive, check=True)
            archive.seek(0)
            subprocess.run(["tar", "-xf", "-", "-C", source], stdin=archive, check=True)
        workers[name] = run.build(source / WORKER, root / name / "build")
    return workers


def create_seeds(workers, root):
    for index, depth in enumerate(DEPTHS):
        for name in SETTINGS.orders[index]:
            seed = root / "seeds" / str(depth) / name
            seed.mkdir(parents=True)
            run.invoke(workers, name, "seed", seed, depth, SETTINGS.edits, FIELD_BYTES)


def seed_hashes(seed):
    return {str(p.relative_to(seed)): run.sha256(p) for p in sorted(seed.rglob("*")) if p.is_file()}


def prove_seed(workers, root, depth, name):
    seed = root / "seeds" / str(depth) / name
    file = seed / "history/History.sqlite"
    with sqlite3.connect(file.as_uri() + "?immutable=1", uri=True) as db:
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError(f"Invalid SQLite seed {file}")
        metadata = plistlib.loads(db.execute("SELECT Z_PLIST FROM Z_METADATA").fetchone()[0])
        entities = sorted(metadata["NSStoreModelVersionHashes"])
        if metadata["NSStoreModelVersionIdentifiers"] != ["History" + name]:
            raise ValueError(f"Wrong production model in {file}")
        indexes = {row[0]: [item[2] for item in db.execute("SELECT * FROM pragma_index_info(?) ORDER BY seqno", row)]
                   for row in db.execute("SELECT name FROM sqlite_schema WHERE type='index'")
                   if row[0] in INDEXES}
        expected_entities = 12 if name == "V1" else 10
        if len(entities) != expected_entities or indexes != ({} if name == "V1" else INDEXES):
            raise ValueError(f"Wrong entity count or indexes in {file}: {entities}, {indexes}")
        table = "ZHISTORYTRANSACTIONRECORD" if name == "V1" else "ZHISTORYOPERATIONRECORD"
        if db.execute(f"SELECT count(*) FROM {table} WHERE ZSTAGE='accepted'").fetchone() != (depth,):
            raise ValueError("Incorrect accepted history depth")
    # Validate the full host/history pairing and seed position without warming through a writer on the source.
    with tempfile.TemporaryDirectory() as temp:
        copy = shutil.copytree(seed, Path(temp) / "fixture")
        run.invoke(workers, name, "open-only", copy, depth, SETTINGS.edits, FIELD_BYTES)
    return {"modelIdentifier": "History" + name, "entities": entities, "customIndexes": indexes,
            "registeredModelHashes": {k: v.hex() for k, v in metadata["NSStoreModelVersionHashes"].items()},
            "seedSHA256": seed_hashes(seed)}


def collect(workers, root):
    started = datetime.now(timezone.utc).isoformat()
    worker_sources = {git("rev-parse", f"{rev}:{WORKER}/Sources") for rev in REVISIONS.values()}
    if len(worker_sources) != 1:
        raise ValueError("The two retained revisions have different workload code")
    builds = {}
    for key, rev in REVISIONS.items():
        exe = workers[key]
        models = sorted(exe.parent.rglob("HistoryV*.mom"))
        if not models:
            raise ValueError(f"Missing compiled Core Data model for {key}")
        builds[key] = {"revision": rev, "productionTree": git("rev-parse", f"{rev}:UndoKit"),
                       "workerSHA256": run.sha256(exe), "librarySHA256": run.sha256(exe.parent / "libUndoKit.dylib"),
                       "compiledModelSHA256": {p.name: run.sha256(p) for p in models}}
    seeds = {str(depth): {name: prove_seed(workers, root, depth, name) for name in workers} for depth in DEPTHS}
    cases = [run.measure_seeded_case(workers, root / "seeds" / str(depth), index, depth, FIELD_BYTES, SETTINGS)
             for index, depth in enumerate(DEPTHS)]
    # A pinned reader changes checkpoint scheduling. This evidence is collected only after all timings.
    for case in cases:
        depth = case["depth"]
        for name, entry in case["backends"].items():
            seed = root / "seeds" / str(depth) / name
            args = Namespace(depth=depth, payload_bytes=FIELD_BYTES)
            entry["pinnedHistoryWAL"] = payload_io.observe(workers[name], seed, "journal-session", args, SETTINGS.edits)
            if seed_hashes(seed) != seeds[str(depth)][name]["seedSHA256"]:
                raise ValueError("A measurement modified a seed")
    return {
        "startedUTC": started, "finishedUTC": datetime.now(timezone.utc).isoformat(),
        "builds": builds, "workerSourceTree": worker_sources.pop(),
        "environment": {"configuration": "Release", "architecture": platform.machine(),
                        "hardware": run.output("sysctl", "-n", "hw.model"), "RAMBytes": int(run.output("sysctl", "-n", "hw.memsize")),
                        "OS": run.output("sw_vers", "-productVersion"), "OSBuild": run.output("sw_vers", "-buildVersion"),
                        "xcode": run.output("xcodebuild", "-version"), "compiler": run.output("swift", "--version")},
        "driverSHA256": {p.name: run.sha256(p) for p in [Path(__file__), run.HERE / "run.py", run.HERE / "payload_io.py"]},
        "workload": {"depths": DEPTHS, "fieldBytes": FIELD_BYTES, "repeats": SETTINGS.repeats,
                     "edits": SETTINGS.edits, "undos": SETTINGS.edits + 1, "freshReopens": SETTINGS.reopens},
        "method": "Two clean archived production revisions. Independent seeds and host SQLite files, matching deterministic "
                  "fields, independently allocated command UUIDs. Six AB/BA paired repeats at each depth. Changes and "
                  "three rotated-order fresh-process reopens use new fixture copies. Full receipts, position, and host "
                  "values verified. Timed calls include normal host work. Launch, copy, and seed creation are untimed. "
                  "OS caches warm/uncontrolled. Median and nearest-rank p95 pool individual calls. Closed history bytes "
                  "include any history sidecars; host bytes are separate. One pinned history-only WAL observation per "
                  "arm and depth on an independent copy. Journal bytes measure local SQLite, not iCloud or flash writes.",
        "seeds": seeds, "cases": cases,
    }


def write_evidence(data, path):
    content = json.dumps(data, indent=2)
    content = re.sub(r"\[\s*(\d+(?:,\s*\d+)*)\s*\]", lambda m: "[" + ", ".join(re.findall(r"\d+", m[1])) + "]", content)
    path.write_text(content + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch-path", type=Path, required=True, help="new directory for both builds and seeds")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    root = args.scratch_path.resolve()
    root.mkdir(parents=True)
    workers = build_workers(root)
    create_seeds(workers, root)
    write_evidence(collect(workers, root), args.output)


if __name__ == "__main__":
    main()
