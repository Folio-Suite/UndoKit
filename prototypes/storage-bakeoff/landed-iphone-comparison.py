#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Recreate the recorded iPhone workload sources and drivers in an empty directory."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def prepare(directory):
    here = Path(__file__).resolve().parent
    repo = here.parents[1]
    record = json.loads((here / "landed-iphone-measurements.json").read_text())
    recipe = record["reproduction"]
    previous = json.loads((here / "core-data-iphone-measurements.json").read_text())
    archived = previous["comparisons"]["covering"]["sourceArtifacts"]
    directory.mkdir(exist_ok=True, parents=True)
    if any(directory.iterdir()):
        raise ValueError("Choose an empty output directory")
    sources = directory / "Sources"
    sources.mkdir()
    for name in ("prepare.py", "device.py"):
        (directory / name).write_text(archived[name])
    for name in record["raw"]["builds"]["shippingV1"]["sourceHashes"]:
        if name == "MobileBenchmark.swift":
            (sources / name).write_text(archived[name])
            continue
        if name == "ResourcePageProbe.swift":
            folder = "prototypes/storage-bakeoff/checks"
        elif name.startswith("Scale"):
            folder = "scripts/scale/Workload"
        else:
            folder = "prototypes/storage-bakeoff/Sources/Bakeoff"
        path = f"{recipe['harnessRevision']}:{folder}/{name}"
        (sources / name).write_bytes(subprocess.check_output(["git", "show", path], cwd=repo))
    changes = "".join(recipe["changesAgainstArchivedHarness"].values())
    subprocess.run(["git", "apply", "--no-index", "-"], cwd=directory, input=changes, text=True, check=True)
    hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources.glob("*.swift")}
    for build in record["raw"]["builds"].values():
        if hashes != build["sourceHashes"]:
            raise ValueError("Extracted workload does not match a measured binary's source seal")
    for command in recipe["commands"][1:]:
        print(command.replace("NEW_DIRECTORY", str(directory)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    prepare(parser.parse_args().directory)
