#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare pruning 999 groups after the same 1,102 deliveries on the scale fixture's host."""

import argparse
import hashlib
import json
import shutil
import sqlite3
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--staged-scale-probe", type=Path, required=True, help="Release ScaleProbe built with the staged overlays")
    cli.add_argument("--worker-paths", type=Path, required=True, help="run.py --direct-sqlite --build-only JSON")
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--lookup-seeds", type=Path, help="also time required-resource lookups on the 2 KiB retained seeds")
    args = cli.parse_args()
    staged = args.staged_scale_probe.resolve()
    products = Path(json.loads(args.worker_paths.read_text())["direct"]).parent
    model = Path("UndoKit_UndoKit.bundle/Contents/Resources/History.momd/HistoryV1.mom")
    if sha(products / model) != sha(staged.parent / model):
        raise ValueError("Use the same staged model in both Release builds")
    sources = HERE / "Sources/Bakeoff"
    workload = REPO / "scripts/scale/Workload"
    inputs = [HERE / "checks/DirectPruningProbe.swift", sources / "Fixture.swift", sources / "SQLite.swift",
              *sorted(sources.glob("Direct*.swift")), workload / "ScaleModel.swift", workload / "ScaleResources.swift"]
    result = {"method": "ScaleHost, scaleCommand, 900 single and 100 two-member groups, 100 inverses, two "
              "restorations, 100-group window and detail holds on the first and displaced group. Time only the "
              "bounded retirement of 999 groups. The staged ScaleProbe also checks checkpoint reconstruction "
              "outside that interval. Run reopen in fresh processes. Sizes are closed SQLite file lengths.",
              "sources": {str(p.relative_to(REPO)): sha(p) for p in inputs},
              "controlSHA256": sha(staged), "modelSHA256": sha(products / model), "runs": []}
    with tempfile.TemporaryDirectory(prefix="undokit-direct-prune-") as work:
        root = Path(work)
        direct = root / "DirectPruningProbe"
        subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                        "-module-cache-path", root / "modules", "-I", products, "-L", products,
                        "-Xlinker", "-rpath", "-Xlinker", products, "-lUndoKit", *inputs, "-o", direct], check=True)
        result["directSHA256"] = sha(direct)
        if args.lookup_seeds:
            result["resourceLookups"] = []
            for depth in (100, 1000, 10000):
                for repeat in range(4):
                    order = ("staged", "direct") if repeat % 2 == 0 else ("direct", "staged")
                    for name in order:
                        with tempfile.TemporaryDirectory(dir=root) as temp:
                            copy = shutil.copytree(args.lookup_seeds / f"{depth}-2048" / name, Path(temp) / name)
                            data = subprocess.check_output([direct, "lookup-" + name, copy], text=True)
                            samples = json.loads(data.splitlines()[-1])
                            if len(samples) != 3 or not all(t > 0 for t in samples):
                                raise ValueError("Incomplete resource lookup diagnostic")
                            result["resourceLookups"].append({"depth": depth, "repeat": repeat + 1,
                                                              "backend": name, "lookupNS": samples})
        for index, seed in enumerate((11, 17, 23, 29, 31, 37)):
            order = ("staged", "direct") if index % 2 == 0 else ("direct", "staged")
            for position, name in enumerate(order, 1):
                with tempfile.TemporaryDirectory(dir=root) as temp:
                    path = Path(temp)
                    fixture = path / "fixture"
                    phases = {}
                    for phase in ("create", "reopen"):
                        report = path / (phase + ".json")
                        if name == "staged":
                            command = [staged, phase, fixture, report]
                            if phase == "create":
                                command += ["1000", str(seed)]
                        else:
                            command = [direct, phase, fixture, str(seed)]
                        output = subprocess.run(command, text=True, capture_output=True)
                        if output.returncode:
                            raise RuntimeError(f"{name} {phase} failed: {output.stderr[-3000:]}")
                        phases[phase] = (json.loads(report.read_text()) if name == "staged"
                                         else json.loads(output.stdout.splitlines()[-1]))
                    made, opened = phases["create"], phases["reopen"]
                    if (opened["deliveries"], opened["members"], opened["hostValue"]) != (1102, 1212, seed * 100_000 + 2000):
                        raise ValueError("Host verification failed")
                    if made["removedGroups"] != 999 or made["consolidationPasses"] != 16:
                        raise ValueError("Mismatched retention workload")
                    dbpath = fixture / "History.sqlite"
                    if Path(str(dbpath) + "-wal").exists() and Path(str(dbpath) + "-wal").stat().st_size:
                        raise ValueError("Expected checkpointed history")
                    with sqlite3.connect(dbpath.as_uri() + "?mode=ro&immutable=1", uri=True) as db:
                        if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                            raise ValueError("Damaged history after pruning")
                        free = db.execute("PRAGMA freelist_count").fetchone()[0]
                        if name == "staged":
                            kept = db.execute("SELECT count(*) FROM ZHISTORYACTIONRECORD").fetchone()[0]
                            retired = db.execute("SELECT count(*) FROM ZHISTORYRETIREDCOMMANDRECORD").fetchone()[0]
                            if (kept, retired) != (115, 999):
                                raise ValueError("Wrong retained actions or receipts")
                        else:
                            if not opened["receiptVerified"] or made["retainedGroups"] != 103:
                                raise ValueError("Lost pruned receipt or protected group")
                    seconds = made["phases"]["retention"] if name == "staged" else made["retentionSeconds"]
                    row = {"seed": seed, "position": position, "backend": name, "retentionSeconds": seconds,
                           "removedGroups": 999, "retainedActions": 115, "passes": 16, "closedSQLiteBytes": dbpath.stat().st_size,
                           "freePages": free, "host": {k: opened[k] for k in ("hostValue", "members", "deliveries")}}
                    result["runs"].append(row)
                    print(f"{seed} {name} {seconds:.4f} seconds", flush=True)
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
