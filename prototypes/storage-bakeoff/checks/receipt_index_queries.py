#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Inspect the verified Core Data open, physical indexes and two-way interrupted-store compatibility."""

import argparse
import hashlib
import json
import shutil
import sqlite3
import subprocess
import tempfile
from contextlib import closing
from pathlib import Path

BACKENDS = ("leanManifest", "receiptIndex")
INDEX = "Z_HistoryOperationRecord_operationReceipts"
COLUMNS = ["ZSCOPEKEY", "ZSEQUENCE", "ZGENERATIONID", "ZCOMMANDID", "ZSTAGE"]


def run(worker, phase, fixture, depth, size, *, trace=False, expected=0):
    command = [str(worker), "core", phase, str(fixture), str(depth), "1", str(size)]
    if trace:
        command += ["-com.apple.CoreData.SQLDebug", "1"]
    completed = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if completed.returncode != expected:
        raise RuntimeError(f"{phase} exited {completed.returncode}: {completed.stdout[-1000:]}")
    if expected == 0 and not any(
        line.startswith("{") and json.loads(line).get("valueVerified") for line in completed.stdout.splitlines()
    ):
        raise ValueError(f"Unverified {phase} on {fixture.name}")
    return completed.stdout


def database(fixture):
    url = (fixture / "history" / "History.sqlite").as_uri() + "?immutable=1"
    return closing(sqlite3.connect(url, uri=True))


def physical_index(db):
    columns = [row[2] for row in db.execute(f"PRAGMA index_info('{INDEX}')")]
    if columns and columns != COLUMNS:
        raise ValueError(f"Unexpected receipt index {columns}")
    return columns


def plans(worker, fixture, depth, size, scratch):
    copy = shutil.copytree(fixture, scratch)
    output = run(worker, "trace", copy, depth, size, trace=True)
    statements = [line.removeprefix("CoreData: sql: ").strip() for line in output.splitlines()
                  if line.startswith("CoreData: sql: SELECT")]
    with database(fixture) as db:
        scope, generation = db.execute("SELECT ZSCOPEKEY,ZGENERATIONID FROM ZHISTORYOPERATIONRECORD LIMIT 1").fetchone()
        queries = {
            "receipts": (next(sql for sql in statements if sql.startswith("SELECT t0.ZCOMMANDID")
                              and "ZHISTORYOPERATIONRECORD" in sql), [scope, generation, "accepted", "acceptancePending", "deliveryStarted", "unresolved"]),
            "retired": (next(sql for sql in statements if sql.startswith("SELECT t0.ZCOMMANDID")
                             and "ZHISTORYRETIREDCOMMANDRECORD" in sql), [scope, generation]),
            "pending": (next(sql for sql in statements if "ZHISTORYOPERATIONRECORD" in sql and "t0.ZSTAGE <> ?" in sql),
                        [scope, "accepted", "rejected", "cancelled"]),
        }
        result = {"index": physical_index(db), "queries": {}}
        for name, (sql, parameters) in queries.items():
            result["queries"][name] = {
                "sql": sql,
                "countsBeforeFirstEdit": statements[:next(i for i, s in enumerate(statements) if "ZCOMMANDID = ?" in s)].count(sql),
                "plan": [row[3] for row in db.execute("EXPLAIN QUERY PLAN " + sql, parameters)],
            }
        if result["index"]:
            receipt = result["queries"]["receipts"]["plan"]
            pending = result["queries"]["pending"]["plan"]
            if not any(f"COVERING INDEX {INDEX}" in s for s in receipt) or not any(INDEX in s for s in pending):
                raise ValueError("Core Data's SQL did not use the intended index")
            # Nonterminal candidates need full managed objects. Confirm that SQLite tests
            # the stage column directly on the index cursor before reading those objects.
            sql, parameters = queries["pending"]
            root = db.execute("SELECT rootpage FROM sqlite_master WHERE name=?", (INDEX,)).fetchone()[0]
            ops = list(db.execute("EXPLAIN " + sql, parameters))
            cursor = next(row[2] for row in ops if row[1] == "OpenRead" and row[3] == root)
            read_stage = [row[0] for row in ops if row[1:4] == ("Column", cursor, COLUMNS.index("ZSTAGE"))]
            before = [row[0] for row in ops if row[1] == "Column" and row[2] != cursor]
            if not read_stage or not before or read_stage[0] >= before[0]:
                raise ValueError("Pending recovery touched the main operation row before filtering its stage")
            result["queries"]["pending"]["stageReadFromIndexBeforeOperation"] = True
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker-paths", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    workers = {name: Path(path) for name, path in json.loads(args.worker_paths.read_text()).items() if name in BACKENDS}
    if set(workers) != set(BACKENDS):
        parser.error("worker JSON must contain leanManifest and receiptIndex")
    evidence = {"sqliteVersion": sqlite3.sqlite_version, "queries": {}, "opens": []}
    with tempfile.TemporaryDirectory(prefix="undokit-receipt-plan-") as temp:
        root = Path(temp)
        for name, writer in workers.items():
            seed = root / name
            run(writer, "seed", seed, 10, 2048)
            evidence["queries"][name] = plans(writer, seed, 10, 2048, root / f"trace-{name}")
            with database(seed) as db:
                before = physical_index(db)
            if bool(before) != (name == "receiptIndex"):
                raise ValueError("Fresh model did not have its intended physical index")
            for other, reader in workers.items():
                tmp = shutil.copytree(seed, root / f"{name}-to-{other}")
                run(reader, "open-only", tmp, 10, 2048)
                run(writer, "crash", tmp, 10, 2048, expected=77)
                run(reader, "recovered", tmp, 10, 2048)
                with database(tmp) as db:
                    after = physical_index(db)
                evidence["opens"].append({"writer": name, "reader": other, "matchedReceiptOpen": True,
                                          "postHostCommitRecoveryUndoRedo": True, "before": before, "after": after})
    evidence["workerSHA256"] = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in workers.items()}
    args.output.write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
