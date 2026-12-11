#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare application-visible storage operations on independent, verified histories."""

import argparse
import hashlib
import json
import math
import platform
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from itertools import permutations
from pathlib import Path


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BACKENDS = ("core", "pointers", "reopen", "readAhead", "operation", "objects")
POINTER_PATCH = HERE / "core-data-pointers.patch"
REOPEN_PATCH = HERE / "core-data-reopen.patch"
READ_AHEAD_PATCH = HERE / "core-data-read-ahead.patch"
OPERATION_PATCH = HERE / "core-data-operation.patch"
COMMAND_FIRST_PATCH = HERE / "core-data-command-first.patch"
SHARED_PATCH = HERE / "core-data-shared-payload.patch"
FAMILY_PATCH = HERE / "core-data-payload-family.patch"
INLINE_FAMILY_PATCH = HERE / "core-data-inline-family.patch"
INLINE_PRUNE_PATCH = HERE / "core-data-inline-prune-fetch.patch"
DIGEST_PATCH = HERE / "core-data-payload-digests.patch"
PACKED_PATCH = HERE / "core-data-inline-packed.patch"
FRAME_PATCH = HERE / "core-data-effect-frame.patch"
POOLED_PACKED_PATCH = HERE / "core-data-pooled-packed.patch"
STAGED_PATCH = HERE / "core-data-staged-actions.patch"
GROUP_GUARD = HERE / "core-data-retained-group-check.patch"
BOUND_MEMBER = HERE / "core-data-bound-member-id.patch"
PREPARED_MANIFEST = HERE / "core-data-prepared-manifest.patch"
RESOURCE_FETCH = HERE / "core-data-resource-fetch.patch"
OBJECT_ID = HERE / "core-data-resource-object-id.patch"
MATERIAL_CHECK = HERE / "core-data-recovery-material-check.patch"
RECEIPT_INDEX = HERE / "core-data-receipt-index.patch"
SCHEMA_BACKENDS = ("guarded", "manifest", "leanManifest", "receiptIndex")
PAYLOAD_BACKENDS = ("operation", "shared", "objects")
DIGEST_BACKENDS = ("inline", "links", "digests")
COMPACT_BACKENDS = ("inline", "digests", "packed", "packedDigests")
# Rotating the six-treatment Williams row places each backend in every slot once
# and places every directed pair of distinct backends in adjacent slots once.
ORDERS = tuple(
    tuple(BACKENDS[(offset + step) % len(BACKENDS)] for step in (0, 1, 5, 2, 4, 3))
    for offset in range(len(BACKENDS))
)


def positive(value):
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def options():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="use a small verification workload")
    comparison = parser.add_mutually_exclusive_group()
    comparison.add_argument("--payload-sharing", action="store_true",
                        help="compare merged Core Data, shared Action payloads and the object store")
    comparison.add_argument("--payload-addresses", action="store_true",
                            help="compare merged inline storage and two ways to address shared bodies")
    comparison.add_argument("--compact-payloads", action="store_true",
                            help="include compact inline effects in the comparison of corrected stores")
    comparison.add_argument("--staged-actions", action="store_true",
                            help="compare inline effects copied at finalization or stored once at acceptance")
    comparison.add_argument("--direct-sqlite", action="store_true",
                            help="compare staged Core Data and direct SQLite using the same Release process image")
    comparison.add_argument("--core-data-schema", action="store_true",
                            help="compare guarded staged Actions, indexed manifest and removal of the redundant resource UUID")
    comparison.add_argument("--receipt-index", action="store_true",
                            help="pair the lean Core Data model with the same model plus a covering receipt index")
    parser.add_argument("--output", type=Path, help="write evidence JSON here (default: stdout)")
    parser.add_argument("--depths", nargs="+", type=positive, metavar="GROUPS")
    parser.add_argument("--payload-bytes", nargs="+", type=positive, metavar="BYTES")
    parser.add_argument("--edits", type=positive, help="edits per repeat, followed by one more Undo")
    parser.add_argument("--repeats", type=positive, help="repeats per case (default: six, or eight for compact/staged effects)")
    parser.add_argument("--reopens", type=positive, help="fresh-process reopens per backend per repeat")
    parser.add_argument("--scratch-path", type=Path,
                        default=Path.home() / "Library/Developer/Xcode/DerivedData/UndoKit/StorageBakeoff")
    parser.add_argument("--build-only", action="store_true", help="build and print backend executable paths as JSON")
    parser.add_argument("--traffic-seeds", type=Path, metavar="NEW_DIR",
                        help="retain closed seeds for I/O estimates (last case, or each GROUPS-BYTES case with --staged-actions)")
    args = parser.parse_args()
    args.orders = tuple(permutations(PAYLOAD_BACKENDS)) if args.payload_sharing else ORDERS
    if args.payload_addresses:
        args.orders = tuple(permutations(DIGEST_BACKENDS))
    if args.compact_payloads:
        args.orders = tuple(tuple(COMPACT_BACKENDS[(i + j) % 4] for j in (0, 1, 3, 2)) for i in range(4))
    if args.staged_actions:
        args.orders = (("inline", "staged"), ("staged", "inline"))
    if args.direct_sqlite:
        args.orders = (("staged", "direct"), ("direct", "staged"))
    if args.core_data_schema:
        args.orders = tuple(permutations(("guarded", "manifest", "leanManifest")))
    if args.receipt_index:
        args.orders = (("leanManifest", "receiptIndex"), ("receiptIndex", "leanManifest"))
    args.depths = args.depths or ([8] if args.smoke else [100, 1000, 10000])
    args.payload_bytes = args.payload_bytes or ([64] if args.smoke else [64, 2048])
    args.edits = args.edits or (3 if args.smoke else 32)
    default_repeats = 8 if args.compact_payloads or args.staged_actions or args.direct_sqlite or args.receipt_index else len(args.orders)
    args.repeats = args.repeats or (2 if args.smoke else default_repeats)
    args.reopens = args.reopens or (1 if args.smoke else 5)
    if min(args.depths) < 3:
        parser.error("depth must allow two Undos into the seed and a Redo")
    if min(args.payload_bytes) < 13:
        parser.error("payload must fit its 13-byte sequence prefix")
    if args.scratch_path.expanduser().resolve().is_relative_to(REPO):
        parser.error("use a build scratch path outside the checkout")
    if args.traffic_seeds and args.traffic_seeds.exists():
        parser.error("--traffic-seeds needs a new directory")
    return args


def output(*args):
    return subprocess.check_output(args, cwd=REPO, text=True).strip()


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(package, scratch):
    command = ["swift", "build", "--package-path", str(package), "--scratch-path", str(scratch),
               "-c", "release"]
    subprocess.run([*command, "--product", "Bakeoff"], stdout=sys.stderr, check=True)
    return Path(output(*command, "--show-bin-path")) / "Bakeoff"


def build_variant(variant, inputs, patches):
    source = variant / "UndoKit"
    if not source.exists():
        variant.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=variant) as temporary:
            staged = Path(temporary) / "UndoKit"
            for path in inputs:
                destination = staged / path.relative_to(REPO)
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, destination)
            for patch in patches:
                subprocess.run(["git", "apply", "--no-index", str(patch)], cwd=staged, check=True)
            # Only complete, successfully patched copies are reusable.
            try:
                staged.rename(source)
            except OSError:
                if not source.is_dir():
                    raise
    return build(source / HERE.relative_to(REPO), variant / "build")


def build_executables(scratch, backends):
    inputs = [REPO / "Package.swift", HERE / "Package.swift"]
    for folder in (REPO / "UndoKit", REPO / "UndoKitTests", REPO / "scripts/scale/Workload",
                   REPO / "scripts/scale/Probe", HERE / "Sources"):
        inputs.extend(p for p in sorted(folder.rglob("*")) if p.is_file())

    # Preserve the original pointer control and its content-addressed build cache.
    digest = hashlib.sha256(POINTER_PATCH.read_bytes())
    for path in inputs:
        digest.update(str(path.relative_to(REPO)).encode() + b"\0" + bytes.fromhex(sha256(path)))
    exes = {}
    if "core" in backends or "objects" in backends:
        stock = build(HERE, scratch / "stock")
        exes.update(core=stock, objects=stock)
    operation = [READ_AHEAD_PATCH, OPERATION_PATCH, COMMAND_FIRST_PATCH]
    inline = [*operation, INLINE_FAMILY_PATCH]
    if set(backends).intersection(("packed", "staged", *SCHEMA_BACKENDS)):
        inline.append(INLINE_PRUNE_PATCH)
    guarded = [*inline, STAGED_PATCH, GROUP_GUARD, BOUND_MEMBER]
    lean = [*guarded, PREPARED_MANIFEST, RESOURCE_FETCH, OBJECT_ID, MATERIAL_CHECK]
    variants = {
        "guarded": [*guarded, MATERIAL_CHECK],
        "manifest": [*guarded, PREPARED_MANIFEST, RESOURCE_FETCH, MATERIAL_CHECK],
        "leanManifest": lean,
        "receiptIndex": [*lean, RECEIPT_INDEX],
        "pointers": [],
        "reopen": [REOPEN_PATCH],
        "readAhead": [READ_AHEAD_PATCH],
        "operation": operation,
        "shared": [*operation, SHARED_PATCH],
        "inline": inline,
        "staged": [*inline, STAGED_PATCH],
        "packed": [*inline, FRAME_PATCH, PACKED_PATCH],
        "links": [*operation, SHARED_PATCH, FAMILY_PATCH],
        "digests": [*operation, SHARED_PATCH, FAMILY_PATCH, DIGEST_PATCH],
        "packedDigests": [*operation, SHARED_PATCH, FAMILY_PATCH, DIGEST_PATCH, FRAME_PATCH, POOLED_PACKED_PATCH],
    }
    for name, patches in variants.items():
        if name not in backends:
            continue
        variant_digest = digest.copy()
        for patch in patches:
            variant_digest.update(patch.read_bytes())
        cache_name = "pointer" if name == "pointers" else name
        variant_dir = scratch / f"{cache_name}-variants" / variant_digest.hexdigest()
        exes[name] = build_variant(variant_dir, inputs, [POINTER_PATCH, *patches])
    if "direct" in backends:
        exes["direct"] = exes["staged"]
    return {name: exes[name] for name in backends}


def environment(exes):
    inputs = [HERE / "Package.swift", HERE / "run.py", POINTER_PATCH, REOPEN_PATCH, READ_AHEAD_PATCH, OPERATION_PATCH,
              COMMAND_FIRST_PATCH,
              *sorted((HERE / "Sources").rglob("*.swift"))]
    artifacts = {}
    if set(exes).intersection(("shared", "links", "digests", "packedDigests")):
        inputs.append(SHARED_PATCH)
    if set(exes).intersection(("links", "digests", "packedDigests")):
        inputs.append(FAMILY_PATCH)
    if "digests" in exes or "packedDigests" in exes:
        inputs.append(DIGEST_PATCH)
    if set(exes).intersection(("inline", "packed", "staged", *SCHEMA_BACKENDS)):
        inputs.append(INLINE_FAMILY_PATCH)
    if set(exes).intersection(("packed", "staged", *SCHEMA_BACKENDS)):
        inputs.append(INLINE_PRUNE_PATCH)
    if set(exes).intersection(("staged", *SCHEMA_BACKENDS)):
        inputs.append(STAGED_PATCH)
    if set(exes).intersection(SCHEMA_BACKENDS):
        inputs.extend([GROUP_GUARD, BOUND_MEMBER, MATERIAL_CHECK])
    if set(exes).intersection(("manifest", "leanManifest", "receiptIndex")):
        inputs.extend([PREPARED_MANIFEST, RESOURCE_FETCH])
    if set(exes).intersection(("leanManifest", "receiptIndex")):
        inputs.append(OBJECT_ID)
    if "receiptIndex" in exes:
        inputs.append(RECEIPT_INDEX)
    if "packed" in exes:
        inputs.append(PACKED_PATCH)
    if "packed" in exes or "packedDigests" in exes:
        inputs.append(FRAME_PATCH)
    if "packedDigests" in exes:
        inputs.append(POOLED_PACKED_PATCH)
    backend_build = {name: "core" if name == "objects" else name for name in exes}
    if "direct" in exes:
        backend_build["direct"] = "staged"
    for backend, exe in exes.items():
        name = backend_build[backend]
        if name in artifacts:
            continue
        model = exe.parent / "UndoKit_UndoKit.bundle"
        compiled = sorted(p for p in model.rglob("*") if p.suffix in (".mom", ".omo"))
        if not compiled:
            raise ValueError(f"missing compiled Core Data model in {model}")
        artifacts[name] = {
            "executableSHA256": sha256(exe), "libUndoKitSHA256": sha256(exe.parent / "libUndoKit.dylib"),
            "modelSHA256": {str(p.relative_to(model)): sha256(p) for p in compiled},
        }
    return {
        "revision": output("git", "rev-parse", "HEAD"),
        "workingTreeStatus": output("git", "status", "--porcelain=v1", "--untracked-files=all").splitlines(),
        "productionTree": output("git", "rev-parse", "HEAD:UndoKit"),
        "sourceSHA256": {str(p.relative_to(HERE)): sha256(p) for p in inputs},
        "artifacts": artifacts, "backendBuild": backend_build,
        "build": "release", "compiler": output("swift", "--version"),
        "xcode": output("xcodebuild", "-version"), "os": output("sw_vers", "-productVersion"),
        "osBuild": output("sw_vers", "-buildVersion"), "arch": platform.machine(),
        "model": output("sysctl", "-n", "hw.model"), "ramBytes": int(output("sysctl", "-n", "hw.memsize")),
    }


def worker_command(exes, backend, phase, directory, depth, edits, size):
    selector = backend if backend in ("objects", "direct") else "core"
    return [str(exes[backend]), selector, phase, str(directory), str(depth), str(edits), str(size)]


def invoke(exes, backend, phase, directory, depth, edits, size):
    command = worker_command(exes, backend, phase, directory, depth, edits, size)
    run = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if run.returncode:
        print(run.stdout, file=sys.stderr)
        raise subprocess.CalledProcessError(run.returncode, command)
    record = json.loads(run.stdout.strip().splitlines()[-1])
    if record.get("valueVerified") is not True:
        raise ValueError(f"{backend} {phase} failed correctness verification: {record}")
    return record


def verify_recovery(exes, backend):
    # Both forks start with the same scope, generation, tokens and domain value. Their
    # next actions produce equal values with different receipts, as a sync mix-up can.
    with tempfile.TemporaryDirectory(prefix="undokit-bakeoff-check-") as tmp:
        root = Path(tmp)
        seed = root / "seed"
        seed.mkdir()

        def check(phase, fixture):
            return invoke(exes, backend, phase, fixture, 3, 1, 64)

        check("seed", seed)
        interrupted = shutil.copytree(seed, root / "interrupted")
        killed = subprocess.run(worker_command(exes, backend, "crash", interrupted, 3, 1, 64))
        if killed.returncode != 77:
            raise ValueError(f"{backend}: expected process exit at host commit, got {killed.returncode}")
        check("recovered", interrupted)
        a = shutil.copytree(seed, root / "a")
        b = shutil.copytree(seed, root / "b")
        for fork in (a, b):
            check("fork", fork)
            check("matched", fork)

        # Replacing an interior receipt leaves the body, generation, history, last
        # accepted token and count unchanged. Also test each direction of set inclusion.
        other_command = "80F06BBC-C55D-405C-ABF8-000000000000"
        changes = {
            "replaced-middle": "UPDATE receipt SET command=:other WHERE sequence=:middle",
            "missing-middle": "DELETE FROM receipt WHERE sequence=:middle",
            "extra": """INSERT INTO receipt (sequence,scope,generation,command,member,before,after)
                       SELECT (SELECT MAX(sequence) + 1 FROM receipt),scope,generation,:other,member,before,after
                       FROM receipt WHERE sequence=:middle""",
        }
        for name, statement in changes.items():
            divergent = shutil.copytree(a, root / name)
            db = sqlite3.connect(divergent / "host.sqlite")
            try:
                sequence = db.execute("SELECT sequence FROM receipt ORDER BY sequence LIMIT 1 OFFSET 1").fetchone()[0]
                amended = db.execute(statement, {"middle": sequence, "other": other_command})
                if amended.rowcount != 1:
                    raise ValueError(f"expected one altered receipt for {name}")
                db.commit()
            finally:
                db.close()
            result = check("refuse-open", divergent)
            if result.get("mismatchRefused") is not True:
                raise ValueError(f"{backend}: expected refusal for {name}")

        # Preserve the complete host document and change only an interior accepted
        # history identity on a closed copy, independently of the host-side controls.
        divergent_history = shutil.copytree(a, root / "history-middle")
        if backend == "direct":
            change = """UPDATE op SET command=? WHERE (scope,seq)=(SELECT scope,seq FROM op
                        WHERE stage='accepted' ORDER BY seq LIMIT 1 OFFSET 1)"""
        elif backend == "objects":
            change = """UPDATE events SET command=? WHERE seq=(SELECT seq FROM events WHERE stage='accepted'
                        ORDER BY seq LIMIT 1 OFFSET 1)"""
        else:
            table = ("ZHISTORYOPERATIONRECORD" if backend in ("operation", "shared", *COMPACT_BACKENDS, "links", "staged", *SCHEMA_BACKENDS)
                     else "ZHISTORYTRANSACTIONRECORD")
            change = f"""UPDATE {table} SET ZCOMMANDID=?, Z_OPT=Z_OPT+1
                         WHERE Z_PK=(SELECT Z_PK FROM {table} WHERE ZSTAGE='accepted'
                         ORDER BY ZSEQUENCE LIMIT 1 OFFSET 1)"""
        db = sqlite3.connect(divergent_history / "history" / "History.sqlite")
        try:
            if db.execute(change, (other_command,)).rowcount != 1:
                raise ValueError("expected one altered history identity")
            db.commit()
        finally:
            db.close()
        if check("refuse-open", divergent_history).get("mismatchRefused") is not True:
            raise ValueError(f"{backend}: expected refusal for changed history identity")

        (a / "history").rename(root / "saved")
        (b / "history").rename(a / "history")
        check("mismatch", a)
        branch = shutil.copytree(seed, root / "branch")
        check("branch", branch)
        check("reopen-branch", branch)
    return {"recoveredHostCommitOnce": True, "refusedMixedForks": True,
            "refusedSharedTipWithReplacedMiddleReceipt": True, "refusedMissingReceipt": True,
            "refusedExtraReceipt": True, "refusedSharedTipWithChangedHistoryReceipt": True,
            "branchedAfterUndoAndReopened": True}


def timings(ns, expected):
    if len(ns) != expected or any(type(t) is not int or t <= 0 for t in ns):
        raise ValueError(f"expected {expected} positive nanosecond samples, got {ns}")
    return ns


def footprint(directory):
    files = {str(p.relative_to(directory)): p.stat().st_size for p in sorted(directory.rglob("*")) if p.is_file()}
    history = sum(n for p, n in files.items() if p.startswith("history/"))
    if not history or not files.get("host.sqlite"):
        raise ValueError(f"missing persisted history or host file in {directory}: {files}")
    return {"historyBytes": history, "hostBytes": sum(n for p, n in files.items() if p.startswith("host.sqlite")),
            "files": files}


def summary(samples):
    ranked = sorted(samples)
    return {"n": len(ranked), "medianMS": statistics.median(ranked) / 1e6,
            "p95MS": ranked[math.ceil(0.95 * len(ranked)) - 1] / 1e6}


def measure_case(exes, directory, case_index, depth, size, args):
    for name in args.orders[case_index % len(args.orders)]:
        seed = directory / name
        seed.mkdir()
        invoke(exes, name, "seed", seed, depth, args.edits, size)
    return measure_seeded_case(exes, directory, case_index, depth, size, args)


def measure_seeded_case(exes, directory, case_index, depth, size, args):
    orders = args.orders
    seed_order = orders[case_index % len(orders)]
    result = {"depth": depth, "payloadBytes": size, "seedOrder": seed_order, "backends": {
        name: {"seedFootprint": footprint(directory / name), "runs": []} for name in seed_order
    }}
    for i in range(args.repeats):
        order = orders[(case_index + i) % len(orders)]
        print(f"Depth {depth}, {size} bytes, repeat {i + 1}/{args.repeats}: {' then '.join(order)}",
              file=sys.stderr, flush=True)
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            repeat = Path(tmp)
            for position, name in enumerate(order):
                fixture = shutil.copytree(directory / name, repeat / name)
                raw = invoke(exes, name, "measure", fixture, depth, args.edits, size)
                result["backends"][name]["runs"].append({
                    "repeat": i + 1, "measureOrder": position + 1,
                    "editNS": timings(raw["editNS"], args.edits),
                    "undoNS": timings(raw["undoNS"], args.edits + 1),
                    "closedFootprint": footprint(fixture), "reopenNS": [], "reopenOrder": [],
                })
            for j in range(args.reopens):
                reopen_order = orders[(case_index + i + j) % len(orders)]
                for position, name in enumerate(reopen_order):
                    # Reopen's untimed semantic check changes the copy. Always start the
                    # next fresh process from the untouched, partially undone fixture.
                    with tempfile.TemporaryDirectory(dir=repeat) as tmp_copy:
                        copy = shutil.copytree(repeat / name, Path(tmp_copy) / "fixture")
                        raw = invoke(exes, name, "reopen", copy, depth, args.edits, size)
                        run = result["backends"][name]["runs"][-1]
                        run["reopenNS"].extend(timings([raw["reopenNS"]], 1))
                        run["reopenOrder"].append(position + 1)

    for backend in result["backends"].values():
        backend["summary"] = {
            metric: summary([t for run in backend["runs"] for t in run[metric + "NS"]])
            for metric in ("edit", "undo", "reopen")
        }
    return result


def main():
    args = options()
    exes = build_executables(args.scratch_path.expanduser().resolve(), args.orders[0])
    if args.build_only:
        print(json.dumps({name: str(exe) for name, exe in exes.items()}))
        return
    results = {
        "startedUTC": datetime.now(timezone.utc).isoformat(), "environment": environment(exes),
        "workload": {"depths": args.depths, "payloadBytes": args.payload_bytes,
                     "editsPerRepeat": args.edits, "undosPerRepeat": args.edits + 1,
                     "pairedRepeats": args.repeats, "freshReopensPerRepeat": args.reopens},
        "method": "Each backend seeds once per case. Each repeat measures edits then Undo on an independent "
                  "copy. All backends finish before fresh-process reopen measurements, each on its own "
                  "copy. Measurement order cycles through balanced orders. Reopen order rotates by sample "
                  "and repeat. All file copying and process "
                  "launches are outside timers. OS and filesystem caches are warm or uncontrolled. "
                  "Footprints are logical file lengths after process exit. Medians pool raw samples "
                  "per operation and case, with nearest-rank p95.",
        "correctness": {name: verify_recovery(exes, name) for name in exes},
        "cases": [],
    }
    for depth in args.depths:
        for size in args.payload_bytes:
            with tempfile.TemporaryDirectory(prefix="undokit-bakeoff-") as tmp:
                case = measure_case(exes, Path(tmp), len(results["cases"]), depth, size, args)
                if args.traffic_seeds:
                    if args.staged_actions or args.direct_sqlite or args.core_data_schema or args.receipt_index:
                        shutil.copytree(tmp, args.traffic_seeds / f"{depth}-{size}")
                    elif len(results["cases"]) + 1 == len(args.depths) * len(args.payload_bytes):
                        shutil.copytree(tmp, args.traffic_seeds)
            results["cases"].append(case)
    evidence = json.dumps(results, indent=2) + "\n"
    if args.output:
        args.output.write_text(evidence)
        print(f"Wrote {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(evidence)


if __name__ == "__main__":
    main()
