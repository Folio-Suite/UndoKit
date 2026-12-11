#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Estimate transfer payload from two cleanly closed snapshots of a single operation."""

import argparse
import hashlib
import json
import shutil
import statistics
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


OPERATIONS = ("edit-one", "undo-one", "open-only")


def snapshot(directory):
    records = {}
    for path in sorted(directory.rglob("*")):
        if not path.is_file():
            continue
        name = path.relative_to(directory).as_posix()
        size = path.stat().st_size
        sidecar = name.endswith(("-shm", "-wal", "-journal", ".owner"))
        if size and name.endswith(("-wal", "-journal")):
            raise ValueError(f"Cannot estimate standalone DB transfer with nonempty journal: {name}")
        with path.open("rb") as source:
            header = source.read(100)
            source.seek(0)
            page = None
            if header.startswith(b"SQLite format 3\0"):
                page = int.from_bytes(header[16:18], "big")
                if page == 1:
                    page = 65536
                if page < 512 or page > 65536 or (page & (page - 1)) or size % page:
                    raise ValueError(f"Unexpected SQLite page size or partial page in {name}")
            digest = hashlib.sha256()
            blocks = []
            for block in iter(lambda: source.read(page or 65536), b""):
                digest.update(block)
                if page:
                    blocks.append(hashlib.sha256(block).digest())
        records[name] = ({"bytes": size, "sha256": digest.hexdigest(), "pageBytes": page,
                          "localSidecar": sidecar}, blocks)
    for required in ("history/History.sqlite", "host.sqlite"):
        if required not in records or not records[required][0]["pageBytes"]:
            raise ValueError(f"Missing SQLite database: {required}")
    return records


def differences(before, after):
    totals = {part: {"changedPayloadBytes": 0, "replacementPayloadBytes": 0}
              for part in ("history", "host")}
    files = {}
    for name in sorted(before.keys() | after.keys()):
        old, old_pages = before.get(name, ({}, []))
        new, new_pages = after.get(name, ({}, []))
        changed = old.get("sha256") != new.get("sha256")
        info = new or old
        files[name] = {"afterBytes": new.get("bytes"), "afterSHA256": new.get("sha256"),
                       "contentChanged": changed}
        if info["localSidecar"]:
            continue
        if name.startswith("history/"):
            part = "history"
        elif name == "host.sqlite":
            part = "host"
        else:
            raise ValueError(f"Unaccounted file in fixture: {name}")
        full_bytes = new.get("bytes", 0) if changed else 0
        delta_bytes = full_bytes
        if new.get("pageBytes"):
            if old and old["pageBytes"] != new["pageBytes"]:
                raise ValueError(f"SQLite page size changed during observation: {name}")
            count = sum(i >= len(old_pages) or block != old_pages[i]
                        for i, block in enumerate(new_pages))
            delta_bytes = count * new["pageBytes"]
            files[name]["changedOrAddedPages"] = count
            files[name]["removedPages"] = max(0, len(old_pages) - len(new_pages))
        totals[part]["changedPayloadBytes"] += delta_bytes
        totals[part]["replacementPayloadBytes"] += full_bytes
    return {"totals": totals, "files": files}


def observe(name, executable, args):
    route = name if name in ("objects", "direct") else "core"

    def run(phase, fixture):
        command = [str(executable), route, phase, str(fixture), str(args.depth), "1", str(args.payload_bytes)]
        stdout = subprocess.check_output(command, text=True)
        if json.loads(stdout.strip().splitlines()[-1]).get("valueVerified") is not True:
            raise ValueError(f"{route} {phase} failed semantic verification")

    with tempfile.TemporaryDirectory(prefix="undokit-traffic-") as tmp:
        if args.seeds:
            seed = args.seeds / name
        else:
            seed = Path(tmp) / "seed"
            seed.mkdir()
            run("seed", seed)
        before = snapshot(seed)
        results = {"seedFiles": {name: info for name, (info, _) in before.items()}, "operations": {}}
        for op in OPERATIONS:
            runs = []
            for _ in range(args.repeats):
                with tempfile.TemporaryDirectory(dir=tmp) as copy:
                    fixture = shutil.copytree(seed, Path(copy) / "fixture")
                    run(op, fixture)
                    runs.append(differences(before, snapshot(fixture)))
            medians = {part: {field: statistics.median(r["totals"][part][field] for r in runs)
                              for field in runs[0]["totals"][part]} for part in ("history", "host")}
            results["operations"][op] = {"medianBytes": medians, "runs": runs}
    return results


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--worker-paths", type=Path, help="read the workers from run.py --build-only JSON")
    cli.add_argument("--stock-bin", type=Path)
    cli.add_argument("--pointer-bin", type=Path)
    cli.add_argument("--reopen-bin", type=Path, help="include the pointer worker with the receipt fetch index")
    cli.add_argument("--read-ahead-bin", type=Path, help="include the pointer worker that hints inspection reads")
    cli.add_argument("--operation-bin", type=Path, help="include the worker with merged operation records")
    cli.add_argument("--output", type=Path, required=True)
    cli.add_argument("--seeds", type=Path, help="reuse closed seed directories named for each backend")
    cli.add_argument("--depth", type=int, default=10000)
    cli.add_argument("--payload-bytes", type=int, default=2048)
    cli.add_argument("--repeats", type=int, default=3)
    args = cli.parse_args()
    if args.depth < 3 or args.payload_bytes < 13 or args.repeats < 1:
        cli.error("expected depth >= 3, payload >= 13 bytes, and at least one observation")
    if args.worker_paths:
        if any((args.stock_bin, args.pointer_bin, args.reopen_bin, args.read_ahead_bin, args.operation_bin)):
            cli.error("--worker-paths already supplies the worker binaries")
        binaries = {name: Path(path).resolve() for name, path in json.loads(args.worker_paths.read_text()).items()}
        if not binaries or binaries.keys() - {"core", "pointers", "reopen", "readAhead", "operation", "shared",
                                               "inline", "links", "digests", "packed", "packedDigests", "staged", "objects", "direct"}:
            cli.error("expected named bake-off workers")
    else:
        if not args.stock_bin or not args.pointer_bin:
            cli.error("supply --worker-paths or both --stock-bin and --pointer-bin")
        binaries = {name: path.resolve() for name, path in {
            "core": args.stock_bin, "pointers": args.pointer_bin, "objects": args.stock_bin,
            "reopen": args.reopen_bin, "readAhead": args.read_ahead_bin, "operation": args.operation_bin,
        }.items() if path}
    hashes = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in binaries.items()}
    libraries = {name: hashlib.sha256((path.parent / "libUndoKit.dylib").read_bytes()).hexdigest()
                 for name, path in binaries.items()}
    if "core" in libraries and "pointers" in libraries and libraries["core"] == libraries["pointers"]:
        cli.error("supply workers linked to distinct stock and pointer UndoKit builds")
    models = {}
    for name, worker in binaries.items():
        bundle = worker.parent / "UndoKit_UndoKit.bundle"
        models[name] = {str(p.relative_to(bundle)): hashlib.sha256(p.read_bytes()).hexdigest()
                        for p in sorted(bundle.rglob("*")) if p.suffix in (".mom", ".omo")}
        if not models[name]:
            cli.error(f"missing compiled model in {bundle}")
    if "reopen" in models and "pointers" in models and models["pointers"] == models["reopen"]:
        cli.error("the reopen worker must use the indexed model")
    if "readAhead" in models and "pointers" in models and models["pointers"] != models["readAhead"]:
        cli.error("the read-ahead worker must use the pointer model")
    if "operation" in models and any(models["operation"] == model for name, model in models.items() if name != "operation"):
        cli.error("the operation worker must use the merged operation model")
    results = {"startedUTC": datetime.now(timezone.utc).isoformat(), "depth": args.depth,
               "payloadBytes": args.payload_bytes, "repeatsPerOperation": args.repeats,
               "seedOrigin": "retained closed fixtures" if args.seeds else "generated by each worker",
               "workerSHA256": hashes, "libUndoKitSHA256": libraries, "modelSHA256": models, "backends": {},
               "method": "Each operation opens and closes a fresh copy of its backend's seed. "
                         "Changed-page payload counts changed or added final SQLite pages at matching "
                         "offsets. Whole-file payload counts the final size of each changed durable file. "
                         "Other durable files use whole-file size in both models. Empty WAL, SHM and "
                         "owner files are recorded separately. Nonempty WAL/rollback journals stop the "
                         "probe. Deletion/truncation, protocol metadata, live WAL churn, conflicts, "
                         "batching, compression and provider chunking are outside these payload models."}
    for name, binary in binaries.items():
        print(f"Measuring {name} closed-file changes", file=sys.stderr, flush=True)
        results["backends"][name] = observe(name, binary, args)
    args.output.write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
