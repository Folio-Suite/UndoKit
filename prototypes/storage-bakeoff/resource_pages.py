#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Measure reference counts and the write cost of maintaining their indexes."""
import argparse
import contextlib
import hashlib
import json
from itertools import permutations
from pathlib import Path
import sqlite3
import subprocess
import tempfile

from payload_io import journal_pages

HERE = Path(__file__).resolve().parent


def invoke(probe, phase, store):
    return json.loads(subprocess.check_output([probe, phase, store], text=True).splitlines()[-1])


def observe(probe, store):
    invoke(probe, "initialize", store)
    wal = store.with_suffix(".sqlite-wal")
    with contextlib.closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        db.execute("SELECT count(*) FROM sqlite_schema").fetchone()
        page_size, = db.execute("PRAGMA page_size").fetchone()
        if wal.stat().st_size:
            raise ValueError("Expected an empty journal")
        writes = invoke(probe, "populate", store)
        journal = journal_pages(wal, page_size)
    reads = invoke(probe, "read", store)
    if len(writes["checkpointNS"]) != 64 or len(reads["pageNS"]) != 4:
        raise ValueError("Expected 64 checkpoints and four verified resource pages")
    with contextlib.closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
        count, = db.execute("SELECT COUNT(*) FROM ZHISTORYRESOURCERECORD").fetchone()
        if count != 16384 or db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError("Wrong resource population or corrupt store")
        plans = {}
        for label, query in {
            "groupedPage": "SELECT ZOBJECTKEY,ZVERSIONKEY,COUNT(ZOBJECTKEY) FROM ZHISTORYRESOURCERECORD "
                           "WHERE ZSTOREID='store' GROUP BY ZOBJECTKEY,ZVERSIONKEY ORDER BY ZOBJECTKEY,ZVERSIONKEY LIMIT 65",
            "owners": "SELECT Z_PK FROM ZHISTORYRESOURCERECORD WHERE ZOWNERTYPE='action' AND ZOWNERKEY IN ('one','two')",
        }.items():
            plans[label] = [row[-1] for row in db.execute("EXPLAIN QUERY PLAN " + query)]
        logical_bytes = db.execute("PRAGMA page_count").fetchone()[0] * page_size
    return {**writes, **reads, "wal": journal, "historyBytes": logical_bytes, "indexPlanDiagnostics": plans}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--worker-paths", type=Path, required=True)
    cli.add_argument("--output", type=Path, required=True)
    args = cli.parse_args()
    workers = json.loads(args.worker_paths.read_text())
    source = HERE / "checks/ResourcePageProbe.swift"
    result = {"method": "Four external stores, 128 object keys each, nil and v1 versions. Each of 64 "
              "checkpoints pins 256 distinct references. Each object/version has 16 owners. Pin the WAL "
              "on creation of checkpoint rows. Time four verified 64-object pages in a fresh process.",
              "probeSHA256": hashlib.sha256(source.read_bytes()).hexdigest(), "runs": []}
    with tempfile.TemporaryDirectory(prefix="undokit-resource-pages-") as temp:
        root = Path(temp)
        probes = {}
        for name, worker in workers.items():
            products = Path(worker).parent
            probes[name] = root / name
            subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
                            "-module-cache-path", root / "modules", "-I", products, "-L", products,
                            "-Xlinker", "-rpath", "-Xlinker", products, "-lUndoKit", source, "-o", probes[name]], check=True)
        orders = list(permutations(probes))
        for repeat in range(6):
            order = orders[repeat % len(orders)]
            for position, name in enumerate(order, 1):
                with tempfile.TemporaryDirectory(dir=root) as case:
                    data = observe(probes[name], Path(case) / "History.sqlite")
                result["runs"].append({"backend": name, "repeat": repeat + 1, "position": position, **data})
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
