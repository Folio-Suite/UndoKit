#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Run the mixed retained-history workload against each frozen Core Data build."""
import argparse
import hashlib
import json
from itertools import permutations
from pathlib import Path
import sqlite3
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--worker-paths", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    args = cli.parse_args()
    workers = json.loads(args.worker_paths.read_text())
    inputs = [HERE / "checks/CoreDataPruningProbe.swift", *sorted((HERE.parents[1] / "scripts/scale/Workload").glob("*.swift"))]
    result = {"method": "Same ScaleWorkload create and fresh-process reopen, with the device memory and disk "
              "budgets for both arms. Each run retires 999 groups in 16 bounded passes.", "sourcesSHA256":
              {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}, "runs": []}
    with tempfile.TemporaryDirectory(prefix="undokit-core-pruning-") as tmp:
        temp = Path(tmp)
        probes = {}
        for name, worker in workers.items():
            products = Path(worker).parent
            probes[name] = temp / name
            subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
                            "-module-cache-path", temp / "modules", "-I", products, "-L", products,
                            "-Xlinker", "-rpath", "-Xlinker", products, "-lUndoKit", *inputs, "-o", probes[name]], check=True)
        orders = list(permutations(workers))
        for i, seed in enumerate((11, 17, 23, 29, 31, 37)):
            order = orders[i % len(orders)]
            for position, name in enumerate(order, 1):
                with tempfile.TemporaryDirectory(dir=temp) as directory:
                    fixture = Path(directory) / "fixture"
                    made, opened = [json.loads(subprocess.check_output([probes[name], phase, fixture, str(seed)],
                                                                        text=True).splitlines()[-1])
                                    for phase in ("create", "reopen")]
                    if (made["removedGroups"], made["consolidationPasses"], opened["deliveries"], opened["members"],
                        opened["hostValue"]) != (999, 16, 1102, 1212, seed * 100_000 + 2000):
                        raise ValueError("Retention or fresh-process readback failed")
                    path = fixture / "History.sqlite"
                    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
                        counts = [db.execute("SELECT count(*) FROM " + table).fetchone()[0] for table in
                                  ("ZHISTORYOPERATIONRECORD", "ZHISTORYACTIONRECORD", "ZHISTORYRETIREDCOMMANDRECORD")]
                        if counts != [103, 115, 999]:
                            raise ValueError(f"Wrong retained operation, action or receipt counts: {counts}")
                    result["runs"].append({"backend": name, "position": position, "seed": seed,
                                           "retentionSeconds": made["phases"]["retention"], "retainedCounts": counts,
                                           "readback": opened, "historyBytes": path.stat().st_size})
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
