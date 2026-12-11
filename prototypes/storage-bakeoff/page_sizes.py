#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare as-grown Core Data histories across page sizes, with and without payload reuse."""

import argparse
import hashlib
import json
import shlex
import sqlite3
import sys
import tempfile
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

sys.dont_write_bytecode = True
import distinct_effects
import payload_io
import run
import traffic


PAGE_PATCH = run.HERE / "core-data-page-size.patch"
FIXTURES = ("repeat", "distinct")
TREATMENTS = {f"{schema}-{size // 1024}K": (schema, size)
              for size in (4096, 8192, 16384) for schema in ("operation", "shared")}


def build_workers(scratch):
    inputs = [run.REPO / "Package.swift", run.HERE / "Package.swift"]
    for root in ("UndoKit", "UndoKitTests", "scripts/scale/Probe", "scripts/scale/Workload",
                 "prototypes/storage-bakeoff/Sources"):
        inputs.extend(p for p in sorted((run.REPO / root).rglob("*")) if p.is_file())
    source = hashlib.sha256()
    for p in inputs:
        source.update(str(p.relative_to(run.REPO)).encode() + b"\0" + bytes.fromhex(run.sha256(p)))
    workers = {}
    for fixture in FIXTURES:
        workers[fixture] = {}
        for schema in ("operation", "shared"):
            patches = [run.POINTER_PATCH, run.READ_AHEAD_PATCH, run.OPERATION_PATCH, run.COMMAND_FIRST_PATCH]
            if schema == "shared":
                patches.append(run.SHARED_PATCH)
            patches.append(PAGE_PATCH)
            if fixture == "distinct":
                patches.append(distinct_effects.EFFECT_PATCH)
            digest = source.copy()
            for patch in patches:
                digest.update(bytes.fromhex(run.sha256(patch)))
            workers[fixture][schema] = run.build_variant(scratch / digest.hexdigest(), inputs, patches)
    return workers


def wrappers(root, workers):
    commands = {}
    for name, (schema, size) in TREATMENTS.items():
        path = root / name
        path.write_text('#!/bin/sh\nif [ "$2" = seed ]; then export UNDOKIT_BAKEOFF_PAGE_SIZE='
                        f'{size}; else unset UNDOKIT_BAKEOFF_PAGE_SIZE; fi\n'
                        f'exec {shlex.quote(str(workers[schema]))} "$@"\n')
        path.chmod(0o700)
        commands[name] = path
    return commands


def inspect_seed(seed, schema, size, fixture, depth):
    file = seed / "history/History.sqlite"
    layout = payload_io.layout(seed, schema == "shared")
    with file.open("rb") as db:
        header = db.read(100)
    with closing(sqlite3.connect(file.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        actual = db.execute("PRAGMA page_size").fetchone()[0]
        pages = db.execute("PRAGMA page_count").fetchone()[0]
    expected = depth + 1 if schema == "shared" and fixture == "repeat" else 2 * depth
    if (header[18:20] != b"\x02\x02" or int.from_bytes(header[16:18], "big") != size or actual != size
            or pages * size != file.stat().st_size or layout["actions"] != depth or layout["storedBodies"] != expected):
        raise ValueError(f"Unexpected file format or payload reuse in {seed}")
    layout.update(pageSize=size, pageCount=pages, walFormat=True)
    if fixture == "distinct":
        layout["distinctEffects"] = distinct_effects.audit(seed, schema, depth)
    return layout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--worker-paths", type=Path, help="prebuilt workers keyed by fixture and schema")
    parser.add_argument("--scratch-path", type=Path, default=Path(tempfile.gettempdir()) / "undokit-page-builds")
    args = parser.parse_args()
    scratch = args.scratch_path.resolve()
    if scratch.is_relative_to(run.REPO):
        parser.error("use a build scratch path outside the checkout")
    if args.worker_paths:
        paths = json.loads(args.worker_paths.read_text())
        workers = {fixture: {name: Path(path).resolve() for name, path in paths[fixture].items()} for fixture in FIXTURES}
    else:
        workers = build_workers(scratch)
    aliases = dict(zip(run.BACKENDS, TREATMENTS))
    orders = tuple(tuple(aliases[name] for name in row) for row in run.ORDERS)
    options = SimpleNamespace(depth=1000, payload_bytes=2048, edits=32, repeats=6, reopens=5, orders=orders)
    evidence = {"startedUTC": datetime.now(timezone.utc).isoformat(),
                "method": "Two independent six-treatment Williams comparisons, one per effect encoding. "
                          "Each worker creates its own SQLite file at the requested page size. Only creation "
                          "gets the size hint. Timed calls verify host values and receipts using run.measure_case. "
                          "Three separate closed-seed copies per operation measure history WAL frames and "
                          "three more measure final changed pages. Read-ahead and durability settings match.",
                "workload": vars(options), "fixtures": {}}
    for index, fixture in enumerate(FIXTURES):
        env = run.environment(workers[fixture])
        for p in (PAGE_PATCH, Path(__file__), distinct_effects.EFFECT_PATCH, Path(distinct_effects.__file__),
                  Path(payload_io.__file__), Path(traffic.__file__)):
            env["sourceSHA256"][p.name] = run.sha256(p)
        with tempfile.TemporaryDirectory(prefix="undokit-page-case-") as tmp:
            root = Path(tmp)
            wrapdir = root / "wrappers"
            wrapdir.mkdir()
            commands = wrappers(wrapdir, workers[fixture])
            case = run.measure_case(commands, root, index, options.depth, options.payload_bytes, options)
            gates = {}
            for name, (schema, size) in TREATMENTS.items():
                seed = root / name
                gates[name] = run.verify_recovery({schema: commands[name]}, schema)
                run.invoke(commands, name, "readonly-check", seed, 8, 1, options.payload_bytes)
                entry = case["backends"][name]
                entry["layout"] = inspect_seed(seed, schema, size, fixture, options.depth)
                entry["wal"] = {phase: [payload_io.observe(commands[name], seed, phase, options) for _ in range(3)]
                                for phase in traffic.OPERATIONS}
                entry["changedPages"] = traffic.observe(name, commands[name], SimpleNamespace(
                    depth=options.depth, payload_bytes=options.payload_bytes, repeats=3, seeds=root))
            if fixture == "distinct":
                encoded = {e["layout"]["distinctEffects"]["orderedIdentitySHA256"] for e in case["backends"].values()}
                if len(encoded) != 1:
                    raise ValueError("Workers produced different distinct effect sequences")
        evidence["fixtures"][fixture] = {"environment": env, "correctness": gates, "case": case}
    args.output.write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
