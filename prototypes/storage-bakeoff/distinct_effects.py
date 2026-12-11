#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare the two Core Data payload layouts when every accepted effect has distinct bytes."""

import argparse
import hashlib
import json
import plistlib
import re
import shutil
import sqlite3
import sys
import tempfile
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

sys.dont_write_bytecode = True
import run


NAMES = ("operation", "shared")
EFFECT_PATCH = run.HERE / "distinct-effects.patch"


def build_workers(scratch, names):
    sources = [run.REPO / "Package.swift", run.HERE / "Package.swift"]
    for directory in ("UndoKit", "UndoKitTests", "scripts/scale/Probe", "scripts/scale/Workload",
                      "prototypes/storage-bakeoff/Sources"):
        sources.extend(p for p in sorted((run.REPO / directory).rglob("*")) if p.is_file())
    identity = hashlib.sha256()
    for path in sources:
        identity.update(str(path.relative_to(run.REPO)).encode() + b"\0" + bytes.fromhex(run.sha256(path)))
    common = [run.POINTER_PATCH, run.READ_AHEAD_PATCH, run.OPERATION_PATCH, run.COMMAND_FIRST_PATCH]
    workers = {}
    for name in names:
        patches = [*common, *([run.SHARED_PATCH] if name == "shared" else []), EFFECT_PATCH]
        key = identity.copy()
        for patch in patches:
            key.update(bytes.fromhex(run.sha256(patch)))
        workers[name] = run.build_variant(scratch / key.hexdigest(), sources, patches)
    return workers


def audit(fixture, backend, commands):
    history = fixture / "history/History.sqlite"
    uri = history.resolve().as_uri() + "?mode=ro&immutable=1"
    journal = Path(str(history) + "-wal")
    if journal.exists() and journal.stat().st_size:
        raise ValueError("Expected a closed history with a checkpointed WAL")
    with closing(sqlite3.connect(uri, uri=True)) as db:
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError("Failed SQLite integrity check")
        queries = []
        for role in ("undo", "redo"):
            if backend == "shared":
                fields = "b.ZFAMILY, b.ZVERSION, b.ZDATA"
                join_body = f" LEFT JOIN ZHISTORYPAYLOADRECORD b ON b.Z_PK=a.Z{role.upper()}BODY"
            else:
                fields = ", ".join("a.Z" + role.upper() + suffix for suffix in ("FAMILY", "VERSION", "PAYLOAD"))
                join_body = ""
            queries.append(f"SELECT o.ZSEQUENCE AS seq, '{role[0]}' AS dir, {fields} FROM ZHISTORYACTIONRECORD a "
                           f"JOIN ZHISTORYOPERATIONRECORD o ON o.Z_PK=a.ZGROUP{join_body}")
        rows = db.execute(" UNION ALL ".join(queries) + " ORDER BY seq, dir")
        snapshot = hashlib.sha256()
        seen = set()
        slots = encoded_bytes = prefix_bytes = domain_bytes = 0
        for sequence, role, family, version, body in rows:
            value = json.loads(plistlib.loads(body)["bytes"])
            prefix, field = value.split(".", 1)
            if prefix != role + str(sequence) or (field and re.fullmatch(r"[0-9]{12}/[A-Z]*", field) is None):
                raise ValueError(f"Unexpected effect at sequence {sequence}")
            identity = hashlib.sha256(family.encode() + b"\0" + str(version).encode() + b"\0" + body).digest()
            seen.add(identity)
            snapshot.update(identity)
            slots += 1
            encoded_bytes += len(body)
            prefix_bytes += len(prefix) + 1
            domain_bytes += len(field)
        if slots != commands * 2 or len(seen) != slots:
            raise ValueError(f"Expected two distinct bodies per operation, found {slots} slots, {len(seen)} bodies")
        result = {"slots": slots, "uniqueBodies": len(seen), "envelopeBytes": encoded_bytes,
                  "domainFieldBytes": domain_bytes, "prefixBytes": prefix_bytes,
                  "orderedIdentitySHA256": snapshot.hexdigest()}
        pages = db.execute("""SELECT name, pagetype, count(*), sum(pgsize), sum(payload), sum(unused)
            FROM dbstat WHERE name IN ('ZHISTORYACTIONRECORD','ZHISTORYPAYLOADRECORD')
            GROUP BY name, pagetype ORDER BY name, pagetype""")
        result["tablePages"] = [
            dict(table=table, type=kind, pages=count, allocated=allocated, payload=used, unused=unused)
            for table, kind, count, allocated, used, unused in pages
        ]
        if backend == "shared":
            (bodies,) = db.execute("SELECT COUNT(*) FROM ZHISTORYPAYLOADRECORD").fetchone()
            if bodies != slots:
                raise ValueError("Unexpected unreferenced or missing payload body")
            result["physicalBodyRows"] = bodies
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--depth", type=int, default=1000)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--scratch-path", type=Path, default=Path(tempfile.gettempdir()) / "undokit-distinct-builds")
    args = parser.parse_args()
    if args.depth < 3 or (not args.build_only and not args.output):
        parser.error("provide --output and depth >= 3")
    scratch = args.scratch_path.expanduser().resolve()
    if scratch.is_relative_to(run.REPO):
        parser.error("place scratch builds outside the checkout")
    workers = build_workers(scratch, NAMES)
    if args.build_only:
        print(json.dumps({name: str(exe) for name, exe in workers.items()}))
        return
    options = SimpleNamespace(edits=32, repeats=6, reopens=5, orders=(NAMES, NAMES[::-1]))
    result = {"environment": run.environment(workers),
              "method": "Every typed effect includes its immutable delivery sequence and direction. "
                        "The original host still stores exactly the same field and receipts. Each repeat "
                        "uses an independent seed copy, alternates AB/BA order, measures 32 edits, 33 Undos "
                        "and five fresh-process verified reopens. Timers and host checks are the main bake-off's. "
                        "The physical audit reads the seed and a separate closed copy after the measured workload.",
              "cases": []}
    for source in (Path(__file__), EFFECT_PATCH):
        result["environment"]["sourceSHA256"][source.name] = run.sha256(source)
    for index, size in enumerate((64, 2048)):
        with tempfile.TemporaryDirectory(prefix="undokit-distinct-") as temp:
            root = Path(temp)
            case = run.measure_case(workers, root, index, args.depth, size, options)
            for name in NAMES:
                seed = root / name
                audit_result = {"seed": audit(seed, name, args.depth)}
                measured = shutil.copytree(seed, root / ("checked-" + name))
                run.invoke(workers, name, "measure", measured, args.depth, options.edits, size)
                audit_result["after"] = audit(measured, name, args.depth + options.edits * 2 + 1)
                case["backends"][name]["payloadAudit"] = audit_result
            for phase in ("seed", "after"):
                digests = {case["backends"][name]["payloadAudit"][phase]["orderedIdentitySHA256"] for name in NAMES}
                if len(digests) != 1:
                    raise ValueError(f"Semantic workload or encoded bodies differ between workers at {phase}")
            result["cases"].append(case)
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
