#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Reopen disposable copies of the four sealed histories with the published 0.2.0 XCFramework."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REVISION = "8d3ab774379413e9f330ce198aa27cb91eb4b74b"
ARCHIVE_SHA256 = "245f5df38fadf55b9113e767b68aa4edbae6c2f2c88b12725dfb01fbc119f211"
# Public release identity from UndoKit-0.2.0-qualification.json.
RELEASE = {
    "candidateID": "0f418528a0ef5f8da9b7855ab4f5867f88bccc86177864f9f0fa7e4d6ce9c8c9",
    "sourceCommit": REVISION,
    "manifestSHA256": "a37248e6920cc1c61fbc1fba7fe155ad1eb7dccccde0134887715523d7a365c6",
    "archiveSHA256": ARCHIVE_SHA256,
}
ROUTES = ("mac-shared", "mac-embedded", "mac-export", "ipad-17.5")
READER_FILES = {"History.sqlite", "History.sqlite-wal", "History.sqlite-shm", "History.sqlite.owner", "HostState.json"}


def check_digest(data, digest, name):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"SHA-256 mismatch for {name}")


def build_reader(archive, work):
    check_digest(archive.read_bytes(), ARCHIVE_SHA256, archive.name)
    subprocess.run(["ditto", "-x", "-k", archive, work], check=True)
    framework = work / "UndoKit.xcframework/macos-arm64_x86_64"
    # Keep the private host and lease from the immutable consumer, excluding its create-mode driver.
    source = subprocess.check_output(["git", "show", f"{REVISION}:scripts/consumer/HostFixture.swift"], cwd=HERE)
    host, marker, _ = source.partition(b"private struct ConsumerReport:")
    if not marker:
        raise ValueError("Missing released consumer host")
    main = work / "Reader.swift"
    main.write_bytes(host + (HERE / "Published020Reader.swift").read_bytes())
    reader = work / "reader"
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-F", framework,
        "-framework", "UndoKit", "-Xlinker", "-rpath", "-Xlinker", framework, main, "-o", reader,
    ], check=True)
    return reader


def verified_copies(evidence, work):
    # The local qualification record is the trust anchor for the private seal.
    record = json.loads((evidence / "Qualification.json").read_bytes())
    data = (evidence / "BaselineFixtures.json").read_bytes()
    check_digest(data, record["evidenceSHA256"]["BaselineFixtures.json"], "BaselineFixtures.json")
    seal = json.loads(data)
    for key, expected in RELEASE.items():
        if record[key] != expected or seal[key] != expected:
            raise ValueError(f"Wrong 0.2.0 release identity: {key}")
    if len(seal["fixtures"]) != len(ROUTES):
        raise ValueError("Expected four sealed histories")

    # Ignore absolute writer paths. Only the fixed names below can enter a disposable copy.
    for route, fixture in zip(ROUTES, seal["fixtures"]):
        hashes = fixture["files"]
        if set(hashes) != READER_FILES | {"ConsumerReport.json"}:
            raise ValueError(f"Incomplete or unexpected seal for {route}")
        copy = work / route
        copy.mkdir()
        for name, digest in hashes.items():
            content = (evidence / route / name).read_bytes()
            check_digest(content, digest, f"{route}/{name}")
            if name in READER_FILES:
                (copy / name).write_bytes(content)


def verify(archive, evidence):
    with tempfile.TemporaryDirectory(prefix="undokit-baseline-") as directory:
        work = Path(directory)
        verified_copies(evidence, work)
        reader = build_reader(archive, work)
        for route in ROUTES:
            subprocess.run([reader, work / route], check=True)
            print(f"{route}: verified original bytes, reopen, receipts, grouped Undo/Redo and close")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="published UndoKit-0.2.0-build2.xcframework.zip")
    parser.add_argument("evidence", type=Path, help="trusted private evidence directory described in README.md")
    args = parser.parse_args()
    verify(args.archive, args.evidence)
