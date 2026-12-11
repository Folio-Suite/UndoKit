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
import statistics
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path


HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BACKENDS = ("core", "objects")


def positive(value):
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def options():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="use a small verification workload")
    parser.add_argument("--output", type=Path, help="write evidence JSON here (default: stdout)")
    parser.add_argument("--depths", nargs="+", type=positive, metavar="GROUPS")
    parser.add_argument("--payload-bytes", nargs="+", type=positive, metavar="BYTES")
    parser.add_argument("--edits", type=positive, help="edits per repeat, followed by one more Undo")
    parser.add_argument("--repeats", type=positive, help="paired repeats per case")
    parser.add_argument("--reopens", type=positive, help="fresh-process reopens per backend per repeat")
    parser.add_argument("--scratch-path", type=Path,
                        default=Path.home() / "Library/Developer/Xcode/DerivedData/UndoKit/StorageBakeoff")
    args = parser.parse_args()
    args.depths = args.depths or ([8] if args.smoke else [100, 1000])
    args.payload_bytes = args.payload_bytes or ([64] if args.smoke else [64, 2048])
    args.edits = args.edits or (3 if args.smoke else 32)
    args.repeats = args.repeats or (2 if args.smoke else 4)
    args.reopens = args.reopens or (1 if args.smoke else 5)
    if min(args.depths) < 3:
        parser.error("depth must allow two Undos into the seed and a Redo")
    if min(args.payload_bytes) < 13:
        parser.error("payload must fit its 13-byte sequence prefix")
    if args.scratch_path.expanduser().resolve().is_relative_to(REPO):
        parser.error("use a build scratch path outside the checkout")
    return args


def output(*args):
    return subprocess.check_output(args, cwd=REPO, text=True).strip()


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(scratch):
    command = ["swift", "build", "--package-path", str(HERE), "--scratch-path", str(scratch),
               "-c", "release"]
    subprocess.run([*command, "--product", "Bakeoff"], stdout=sys.stderr, check=True)
    return Path(output(*command, "--show-bin-path")) / "Bakeoff"


def environment(exe):
    inputs = [HERE / "Package.swift", HERE / "run.py", *sorted((HERE / "Sources").rglob("*.swift"))]
    return {
        "revision": output("git", "rev-parse", "HEAD"),
        "workingTreeStatus": output("git", "status", "--porcelain=v1", "--untracked-files=all").splitlines(),
        "productionTree": output("git", "rev-parse", "HEAD:UndoKit"),
        "sourceSHA256": {str(p.relative_to(HERE)): sha256(p) for p in inputs},
        "executableSHA256": sha256(exe),
        "build": "release", "compiler": output("swift", "--version"),
        "xcode": output("xcodebuild", "-version"), "os": output("sw_vers", "-productVersion"),
        "osBuild": output("sw_vers", "-buildVersion"), "arch": platform.machine(),
        "model": output("sysctl", "-n", "hw.model"), "ramBytes": int(output("sysctl", "-n", "hw.memsize")),
    }


def invoke(exe, backend, phase, directory, depth, edits, size):
    command = [str(exe), backend, phase, str(directory), str(depth), str(edits), str(size)]
    run = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    if run.returncode:
        print(run.stdout, file=sys.stderr)
        raise subprocess.CalledProcessError(run.returncode, command)
    record = json.loads(run.stdout.strip().splitlines()[-1])
    if record.get("valueVerified") is not True:
        raise ValueError(f"{backend} {phase} failed correctness verification: {record}")
    return record


def verify_recovery(exe, backend):
    # Both forks start with the same scope, generation, tokens and domain value. Their
    # next actions produce equal values with different receipts, as a sync mix-up can.
    with tempfile.TemporaryDirectory(prefix="undokit-bakeoff-check-") as tmp:
        root = Path(tmp)
        seed = root / "seed"
        seed.mkdir()

        def check(phase, fixture):
            return invoke(exe, backend, phase, fixture, 3, 1, 64)

        check("seed", seed)
        interrupted = shutil.copytree(seed, root / "interrupted")
        killed = subprocess.run([str(exe), backend, "crash", str(interrupted), "3", "1", "64"])
        if killed.returncode != 77:
            raise ValueError(f"{backend}: expected process exit at host commit, got {killed.returncode}")
        check("recovered", interrupted)
        a = shutil.copytree(seed, root / "a")
        b = shutil.copytree(seed, root / "b")
        for fork in (a, b):
            check("fork", fork)
            check("matched", fork)
        (a / "history").rename(root / "saved")
        (b / "history").rename(a / "history")
        check("mismatch", a)
    return {"recoveredHostCommitOnce": True, "refusedMixedForks": True}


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


def measure_case(exe, directory, case_index, depth, size, args):
    result = {"depth": depth, "payloadBytes": size, "backends": {}}
    first_order = BACKENDS if case_index % 2 == 0 else BACKENDS[::-1]
    result["seedOrder"] = first_order
    for name in first_order:
        seed = directory / name
        seed.mkdir()
        invoke(exe, name, "seed", seed, depth, args.edits, size)
        result["backends"][name] = {"seedFootprint": footprint(seed), "runs": []}

    for i in range(args.repeats):
        order = first_order if i % 2 == 0 else first_order[::-1]
        print(f"Depth {depth}, {size} bytes, pair {i + 1}/{args.repeats}: {' then '.join(order)}",
              file=sys.stderr, flush=True)
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            pair = Path(tmp)
            for position, name in enumerate(order):
                fixture = shutil.copytree(directory / name, pair / name)
                raw = invoke(exe, name, "measure", fixture, depth, args.edits, size)
                result["backends"][name]["runs"].append({
                    "repeat": i + 1, "measureOrder": position + 1,
                    "editNS": timings(raw["editNS"], args.edits),
                    "undoNS": timings(raw["undoNS"], args.edits + 1),
                    "closedFootprint": footprint(fixture), "reopenNS": [],
                })
            for j in range(args.reopens):
                reopen_order = order if j % 2 == 0 else order[::-1]
                for name in reopen_order:
                    # Reopen's untimed semantic check changes the copy. Always start the
                    # next fresh process from the untouched, partially undone fixture.
                    with tempfile.TemporaryDirectory(dir=pair) as tmp_copy:
                        copy = shutil.copytree(pair / name, Path(tmp_copy) / "fixture")
                        raw = invoke(exe, name, "reopen", copy, depth, args.edits, size)
                        result["backends"][name]["runs"][-1]["reopenNS"].extend(timings([raw["reopenNS"]], 1))

    for backend in result["backends"].values():
        backend["summary"] = {
            metric: summary([t for run in backend["runs"] for t in run[metric + "NS"]])
            for metric in ("edit", "undo", "reopen")
        }
    return result


def main():
    args = options()
    exe = build(args.scratch_path.expanduser().resolve())
    results = {
        "startedUTC": datetime.now(timezone.utc).isoformat(), "environment": environment(exe),
        "workload": {"depths": args.depths, "payloadBytes": args.payload_bytes,
                     "editsPerRepeat": args.edits, "undosPerRepeat": args.edits + 1,
                     "pairedRepeats": args.repeats, "freshReopensPerRepeat": args.reopens},
        "method": "Each backend seeds once per case. Each repeat measures edits then Undo on an independent "
                  "copy. Both backends finish before fresh-process reopen measurements, each on its own "
                  "copy. Reopen order alternates by sample and repeat. All file copying and process "
                  "launches are outside timers. OS and filesystem caches are warm or uncontrolled. "
                  "Footprints are logical file lengths after process exit. Medians pool raw samples "
                  "per operation and case, with nearest-rank p95.",
        "correctness": {name: verify_recovery(exe, name) for name in BACKENDS},
        "cases": [],
    }
    for depth in args.depths:
        for size in args.payload_bytes:
            with tempfile.TemporaryDirectory(prefix="undokit-bakeoff-") as tmp:
                case = measure_case(exe, Path(tmp), len(results["cases"]), depth, size, args)
            results["cases"].append(case)
    evidence = json.dumps(results, indent=2) + "\n"
    if args.output:
        args.output.write_text(evidence)
        print(f"Wrote {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(evidence)


if __name__ == "__main__":
    main()
