#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Count retained payloads and observe SQLite journal traffic separately from timed runs."""

import argparse
import hashlib
import json
import shutil
import sqlite3
import struct
import subprocess
import tempfile
import zlib
from itertools import permutations
from collections import Counter
from pathlib import Path


def layout(seed, shared, digest_keys=False, packed=False):
    file = seed / "history/History.sqlite"
    with sqlite3.connect(file.as_uri() + "?mode=ro&immutable=1", uri=True) as db:
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError(f"damaged seed: {file}")
        tables = dict(db.execute("""
            SELECT s.tbl_name, sum(d.pgsize) FROM dbstat d JOIN sqlite_schema s ON s.name=d.name
            GROUP BY s.tbl_name ORDER BY s.tbl_name
        """))
        actions, = db.execute("SELECT count(*) FROM ZHISTORYACTIONRECORD").fetchone()
        if shared:
            bodies, payload_bytes = db.execute("SELECT count(*), sum(length(ZDATA)) FROM ZHISTORYPAYLOADRECORD").fetchone()
            undo, redo, key = ("ZUNDODIGEST", "ZREDODIGEST", "ZDIGEST") if digest_keys else ("ZUNDOBODY", "ZREDOBODY", "Z_PK")
            missing, = db.execute(f"""
                SELECT count(*) FROM ZHISTORYACTIONRECORD a
                LEFT JOIN ZHISTORYPAYLOADRECORD u ON a.{undo}=u.{key}
                LEFT JOIN ZHISTORYPAYLOADRECORD r ON a.{redo}=r.{key}
                WHERE u.{key} IS NULL OR r.{key} IS NULL
            """).fetchone()
            orphan, = db.execute(f"""
                SELECT count(*) FROM ZHISTORYPAYLOADRECORD p
                WHERE NOT EXISTS (SELECT 1 FROM ZHISTORYACTIONRECORD WHERE {undo}=p.{key})
                  AND NOT EXISTS (SELECT 1 FROM ZHISTORYACTIONRECORD WHERE {redo}=p.{key})
            """).fetchone()
            if missing or orphan:
                raise ValueError(f"{missing} Actions missing a body, {orphan} orphaned bodies")
        else:
            bodies = 2 * actions
            payload_bytes, = db.execute("""
                SELECT sum(length(ZUNDOPAYLOAD) + length(ZREDOPAYLOAD)) FROM ZHISTORYACTIONRECORD
            """).fetchone()
        result = {"actions": actions, "storedBodies": bodies, "encodedBodyBytes": payload_bytes,
                  "historyFileBytes": file.stat().st_size, "allocatedBytesByTableIncludingIndexes": tables}
        if packed:
            slots = ("SELECT ZDATA FROM ZHISTORYPAYLOADRECORD" if shared else
                     "SELECT ZUNDOPAYLOAD FROM ZHISTORYACTIONRECORD UNION ALL SELECT ZREDOPAYLOAD FROM ZHISTORYACTIONRECORD")
            raw_count = deflate_count = original_bytes = 0
            for (frame,) in db.execute(slots):
                if frame[:1] == b"\x10":
                    raw_count += 1
                    original_bytes += len(frame) - 1
                elif frame[:1] == b"\x11" and len(frame) > 5:
                    size = int.from_bytes(frame[1:5], "big")
                    if not len(frame) <= size <= 64 * 1024 * 1024:
                        raise ValueError("invalid packed effect size")
                    decoder = zlib.decompressobj(-15)
                    body = decoder.decompress(frame[5:], size + 1)
                    if not decoder.eof or decoder.unused_data or len(body) != size:
                        raise ValueError("invalid packed effect stream")
                    deflate_count += 1
                    original_bytes += len(body)
                else:
                    raise ValueError("invalid packed effect header")
            if raw_count + deflate_count != bodies:
                raise ValueError("missing stored effects")
            result.update(rawFrames=raw_count, deflateFrames=deflate_count, originalEncodedBodyBytes=original_bytes)
        return result


def journal_pages(wal, page_bytes):
    data = wal.read_bytes()
    if not data:
        return {"pagesWritten": 0, "distinctPageNumbers": 0, "commitFrames": 0, "walBytes": 0}
    magic, version, encoded_page = struct.unpack_from(">III", data)
    frame_size = page_bytes + 24
    if (magic not in (0x377f0682, 0x377f0683) or version != 3007000
            or encoded_page != page_bytes or (len(data) - 32) % frame_size):
        raise ValueError("unexpected SQLite WAL header or incomplete frame")
    pages = []
    commits = 0
    for i in range(32, len(data), frame_size):
        page, end_size = struct.unpack_from(">II", data, i)
        if page == 0 or data[i + 8:i + 16] != data[16:24]:
            raise ValueError("unexpected reused frame in previously empty WAL")
        pages.append(page)
        commits += bool(end_size)
    if not pages or end_size == 0:
        raise ValueError("expected a committed WAL")
    return {"pagesWritten": len(pages), "distinctPageNumbers": len(set(pages)),
            "commitFrames": commits, "walBytes": len(data)}


def physical_schema(seed):
    path = seed / "history/History.sqlite"
    with sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True) as db:
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise ValueError(f"Damaged seed: {path}")
        tables = {name: [col for col, in db.execute("SELECT name FROM pragma_table_info(?) ORDER BY cid", (name,))]
                  for name, in db.execute("SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name")}
        indexes = [name for name, in db.execute("SELECT name FROM sqlite_schema WHERE type='index' ORDER BY name")]
        return {"tables": tables, "indexes": indexes, "historyFileBytes": path.stat().st_size}


def observe(worker, seed, mode, args, edits=1, route="core"):
    with tempfile.TemporaryDirectory(prefix="undokit-payload-io-") as temp:
        copy = shutil.copytree(seed, Path(temp) / "fixture")
        history = copy / "history/History.sqlite"
        wal = history.with_name(history.name + "-wal")
        with sqlite3.connect(history.as_uri() + "?mode=ro", uri=True) as db:
            db.execute("BEGIN")
            db.execute("SELECT count(*) FROM sqlite_schema").fetchone()
            page_bytes, = db.execute("PRAGMA page_size").fetchone()
            if db.execute("PRAGMA journal_mode").fetchone() != ("wal",) or wal.stat().st_size:
                raise ValueError("WAL probe requires a checkpointed seed")
            result = subprocess.check_output([worker, route, mode, copy, str(args.depth), str(edits),
                                              str(args.payload_bytes)], text=True)
            report = json.loads(result.splitlines()[-1])
            if not report.get("valueVerified"):
                raise ValueError("worker did not verify host state")
            result = journal_pages(wal, page_bytes)
            if mode in ("measure", "journal-session"):
                if len(report["editNS"]) != edits or len(report["undoNS"]) != edits + 1:
                    raise ValueError("worker did not complete the requested edit and Undo burst")
            if mode == "journal-session":
                opened, edited, undone = report["walSizeAfterOpenEditsUndos"]
                if not 0 <= opened < edited < undone <= result["walBytes"]:
                    raise ValueError("expected monotonic pinned journal positions")
                result.update(openBytes=opened, editBytes=edited-opened, undoBytes=undone-edited,
                              closeBytes=result["walBytes"]-undone)
            return result


def writes_by_stage(statements):
    """Keep each committed set of history-row writes from one verified, warmed call."""
    commits = []
    writes = []
    for sql in statements:
        if sql.startswith(("INSERT ", "UPDATE ", "DELETE ")) and "ZHISTORY" in sql:
            writes.append(sql)
        elif sql == "COMMIT" and writes:
            commits.append(writes)
            writes = []
    stages = ("prepare", "deliveryStarted", "acceptedEvidence", "finalize")
    if writes or len(commits) != len(stages) or any(
        not any("ZHISTORYOPERATIONRECORD" in sql and "ZSTAGE" in sql for sql in commit)
        for commit in commits
    ):
        raise ValueError("expected four committed history stage changes")
    return dict(zip(stages, commits))


def statements(worker, seed, args, trace_stages=False):
    with tempfile.TemporaryDirectory(prefix="undokit-payload-sql-") as temp:
        copy = shutil.copytree(seed, Path(temp) / "fixture")
        run = subprocess.run([worker, "core", "trace", copy, str(args.depth), "1", str(args.payload_bytes),
                              "-com.apple.CoreData.SQLDebug", "1"], text=True, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, check=True)
        lines = run.stdout
        if '"valueVerified":true' not in lines:
            raise ValueError("unverified SQL trace")
        counts = {}
        for phase in ("EDIT", "UNDO"):
            segment = lines.split(f"BAKEOFF-SQL {phase} BEGIN\n")[1].split(f"BAKEOFF-SQL {phase} END\n")[0]
            sql = [line[len("CoreData: sql: "):] for line in segment.splitlines() if line.startswith("CoreData: sql: ")]
            counts[phase] = dict(Counter(statement.split()[0] for statement in sql))
            if not counts[phase].get("COMMIT"):
                raise ValueError("missing SQL trace")
            if trace_stages:
                counts[phase] = {"statementCounts": counts[phase], "writesByStage": writes_by_stage(sql)}
        return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker-paths", type=Path, required=True)
    parser.add_argument("--seeds", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--depth", type=int, default=10000)
    parser.add_argument("--payload-bytes", type=int, default=2048)
    parser.add_argument("--burst-edits", type=int, default=0,
                        help="also pin the WAL across a session of N edits then N+1 Undos, on three new copies")
    args = parser.parse_args()
    if args.burst_edits < 0:
        parser.error("--burst-edits must be nonnegative")
    workers = json.loads(args.worker_paths.read_text())
    evidence = {"method": "Each diagnostic uses an independent copy of a checkpointed seed. An open read transaction "
                          "pins a previously empty history WAL across the public open, operation and close. Frames "
                          "count writes to SQLite's history journal, including repeated page numbers. SQLDebug is "
                          "separate and traces warmed edit/Undo. Timed workloads have neither diagnostic enabled.",
                "depth": args.depth, "payloadBytes": args.payload_bytes, "backends": {}}
    staged_trace = bool({"staged", "guarded", "manifest", "leanManifest", "receiptIndex"}.intersection(workers))
    if staged_trace:
        evidence["sqlMethod"] = ("Four successive commits containing history-row writes mark prepare, delivery start, "
                                 "acceptance and finalization. SQLDebug prints parameterized statements, including "
                                 "unpopulated columns in INSERT statements. The independent WAL probe measures bytes.")
    for name in (k for k in workers if k in ("operation", "shared", "inline", "links", "digests", "packed", "packedDigests", "staged", "direct", "guarded", "manifest", "leanManifest", "receiptIndex")):
        worker = Path(workers[name])
        seed = (args.seeds / name).resolve()
        route = "direct" if name == "direct" else "core"
        result = {
            "workerSHA256": hashlib.sha256(worker.read_bytes()).hexdigest(),
            "wal": {op: [observe(worker, seed, op, args, route=route) for _ in range(3)]
                    for op in ("open-only", "edit-one", "undo-one")},
        }
        if {"direct", "guarded", "manifest", "leanManifest", "receiptIndex"}.intersection(workers):
            result["physicalSchema"] = physical_schema(seed)
        if name != "direct":
            result["layout"] = layout(seed, name not in ("operation", "inline", "packed", "staged", "guarded", "manifest", "leanManifest", "receiptIndex"),
                                      name in ("digests", "packedDigests"), name in ("packed", "packedDigests"))
            if result["layout"]["actions"] != args.depth:
                raise ValueError("wrong seed depth")
            result["sql"] = statements(worker, seed, args, trace_stages=staged_trace)
        evidence["backends"][name] = result
    if args.burst_edits:
        names = tuple(evidence["backends"])
        burst = {"edits": args.burst_edits, "undos": args.burst_edits + 1, "runs": []}
        orders = permutations(names) if set(names) == {"guarded", "manifest", "leanManifest"} else (names, names[::-1], names)
        for order in orders:
            journal = {name: observe(Path(workers[name]), (args.seeds / name).resolve(),
                                    "journal-session" if {"direct", "manifest", "leanManifest"}.intersection(workers) else "measure", args, edits=args.burst_edits,
                                    route="direct" if name == "direct" else "core") for name in order}
            burst["runs"].append({"order": order, "journal": journal})
        evidence["sessionWAL"] = burst
    args.output.write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
