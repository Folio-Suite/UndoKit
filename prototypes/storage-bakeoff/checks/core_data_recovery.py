#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Qualify Core Data layouts with real subprocess boundaries and damaged disposable copies."""

import argparse
from contextlib import closing, contextmanager
import hashlib
import json
import plistlib
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile

sys.dont_write_bytecode = True
import storage_parity as parity

ACTION = "ZHISTORYACTIONRECORD"
OPERATION = "ZHISTORYOPERATIONRECORD"
MEMBER = "ZHISTORYMEMBERRECORD"
COMMAND = parity.COMMAND
TUPLE = ("FAMILY", "VERSION", "PAYLOAD", "DIGEST")


@contextmanager
def snapshot(directory):
    # SQLite read transactions can update SHM marks. Always inspect a disposable copy.
    with tempfile.TemporaryDirectory(dir=directory.parent) as tmp:
        copy = shutil.copytree(directory, Path(tmp) / "copy")
        with closing(sqlite3.connect((copy / "History.sqlite").as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("PRAGMA quick_check").fetchall() == [("ok",)]
            yield db


def inspect(layout, directory):
    with snapshot(directory) as db:
        columns = {r[1] for r in db.execute(f"PRAGMA table_info({OPERATION})")}
        manifest = "ZPREPAREDMANIFEST" in columns
        assert manifest == (layout == "manifest"), (layout, columns)
        result = db.execute(f"SELECT Z_PK,ZSTAGE FROM {OPERATION} WHERE ZCOMMANDID=?", (COMMAND,)).fetchone()
        pk, stage = result or (None, None)
        if manifest:
            assert not db.execute("SELECT name FROM sqlite_schema WHERE name=?", (MEMBER,)).fetchall()
            row = db.execute(f"SELECT ZPREPAREDMANIFEST FROM {OPERATION} WHERE ZCOMMANDID=?", (COMMAND,)).fetchone()
            frame = row[0] if row else None
            inputs = int(frame is not None)
        else:
            frame = None
            inputs = db.execute(f"SELECT COUNT(*) FROM {MEMBER}").fetchone()[0]
        cols = ["Z_PK","Z_OPT","ZORDINAL","ZMEMBERID","ZUNDOFAMILY","ZUNDOVERSION","ZUNDOPAYLOAD",
                "ZREDOFAMILY","ZREDOVERSION","ZREDOPAYLOAD","ZUNDODIGEST","ZREDODIGEST"]
        effects = list(db.execute(f"SELECT {','.join(cols)} FROM {ACTION} WHERE ZGROUP=? ORDER BY ZORDINAL", (pk,)))
        if effects:
            assert [(r[2],r[4],r[5],r[6],r[7],r[8],r[9]) for r in effects] == [
                (0,parity.FAMILY,9,b"0",parity.FAMILY,9,b"4"), (1,parity.FAMILY,9,b"4",parity.FAMILY,9,b"7")]
        return {"stage":stage, "inputRows":inputs, "preparedManifestBytes":len(frame) if frame else 0,
                "preparedManifestSHA256":hashlib.sha256(frame).hexdigest() if frame else None,
                "effects":[[v.hex() if isinstance(v,bytes) else v for v in r] for r in effects]}


def damage_actions(db, kind):
    target = f"FROM {ACTION} WHERE ZGROUP=(SELECT Z_PK FROM {OPERATION} WHERE ZCOMMANDID=?)"
    rows = db.execute(f"SELECT Z_PK {target} ORDER BY ZORDINAL", (COMMAND,)).fetchall()
    assert len(rows) == 2
    a, b = (r[0] for r in rows)
    if kind == "validWrongMember":
        db.execute(f"UPDATE {ACTION} SET ZMEMBERID=? WHERE Z_PK=?", ("C0FFEE00-0000-4000-8000-000000000011",a))
    elif kind == "duplicateMember":
        db.execute(f"UPDATE {ACTION} SET ZMEMBERID=(SELECT ZMEMBERID FROM {ACTION} WHERE Z_PK=?) WHERE Z_PK=?", (b,a))
    else:
        # Transplant the full self-consistent family, version, opaque payload and digest.
        # Moving bytes without the original digest is a different, weaker fault.
        first_fields = ["ZUNDO"+suffix for suffix in TUPLE]
        second_fields = [("ZREDO" if kind == "swapDirections" else "ZUNDO")+suffix for suffix in TUPLE]
        second_id = a if kind == "swapDirections" else b
        def select(pk, fields):
            return db.execute(f"SELECT {','.join(fields)} FROM {ACTION} WHERE Z_PK=?", (pk,)).fetchone()
        def update(pk, fields, values):
            cols = ",".join(field+"=?" for field in fields)
            assert db.execute(f"UPDATE {ACTION} SET {cols} WHERE Z_PK=?", (*values,pk)).rowcount == 1
        left, right = select(a,first_fields), select(second_id,second_fields)
        assert left != right
        update(a,first_fields,right)
        update(second_id,second_fields,left)


def pending_damage(exe, copy):
    host = parity.digest(copy / "host.json")
    observed = parity.run(exe,"probe-pending",copy)
    assert parity.digest(copy / "host.json") == host
    if not observed["safeRefusal"]:
        return observed
    checks = [parity.run(exe,"corrupt",copy), parity.run(exe,"corrupt",copy)]
    with snapshot(copy) as db:
        assert db.execute(f"SELECT ZSTAGE FROM {OPERATION} WHERE ZCOMMANDID=?", (COMMAND,)).fetchone() == ("acceptancePending",)
    assert parity.digest(copy / "host.json") == host
    return {**observed,"hostBeforeAndAfterSHA256":host,"repeatedReconciliation":checks}


def published_damage(exe, copy):
    path = copy / "host.json"
    before = json.loads(path.read_bytes())
    original = parity.digest(path)
    result = parity.run(exe,"probe-damaged-undo",copy)
    after = json.loads(path.read_bytes())
    return {**result, "originalMembers":before["receipts"][0]["members"],
            "newReceipts":after["receipts"][len(before["receipts"]):],
            "hostBeforeSHA256":original, "hostAfterSHA256":parity.digest(path)}


def extra_cases(layout, exe, root):
    pending = root / "pending"
    pending.mkdir()
    parity.run(exe,"crash-acceptance",pending,78)
    accepted = shutil.copytree(pending,root / "accepted")
    parity.run(exe,"recover",accepted)
    results = {"publishedBinding":{}, "pendingBinding":{}}
    for name in ("validWrongMember","duplicateMember","swapMemberUndoTuples","swapDirections"):
        for stage, source, check in (("publishedBinding",accepted,published_damage), ("pendingBinding",pending,pending_damage)):
            damaged = shutil.copytree(source,root / (stage+"-"+name))
            with closing(sqlite3.connect(damaged / "History.sqlite")) as db, db:
                damage_actions(db,name)
            results[stage][name] = check(exe,damaged)
    prep = root / "prepared"
    prep.mkdir()
    parity.run(exe,"crash-prepared",prep,76)
    before = inspect(layout,prep)
    assert before["stage"] == "prepared" and before["inputRows"] and not before["effects"]
    cancelled = parity.run(exe,"cancelled-preparation",prep)
    after = inspect(layout,prep)
    assert after["stage"] == "cancelled"
    if layout == "manifest":
        assert not after["inputRows"]
    results["preparedBeforeHost"] = {"pending":before,"final":after,"retry":cancelled}
    if layout == "manifest":
        stale = root / "delivery-input-damage"
        stale.mkdir()
        parity.run(exe,"crash-host",stale,77)
        host_hash = parity.digest(stale / "host.json")
        with closing(sqlite3.connect(stale / "History.sqlite")) as db, db:
            assert db.execute(f"UPDATE {OPERATION} SET ZPREPAREDMANIFEST=NULL WHERE ZCOMMANDID=?",(COMMAND,)).rowcount == 1
        results["damagedInputBeforeAcceptedEvidence"] = parity.run(exe,"damaged-host-input",stale)
        assert parity.digest(stale / "host.json") == host_hash
        other = root / "other-generation"
        other.mkdir()
        parity.run(exe,"crash-acceptance",other,78)
        sql = f"SELECT ZPREPAREDMANIFEST FROM {OPERATION} WHERE ZCOMMANDID=?"
        with snapshot(other) as db:
            wrapped = db.execute(sql,(COMMAND,)).fetchone()[0]
        with snapshot(pending) as db:
            original = db.execute(sql,(COMMAND,)).fetchone()[0]
        assert wrapped != original
        results["preparedManifestDamage"] = {}
        for name, altered in [("loss",None),("truncation",original[:-1]),("foreignGeneration",wrapped),
                              ("trailingBytes",original+b"\0")]:
            damaged = shutil.copytree(pending,root / ("manifest-"+name))
            with closing(sqlite3.connect(damaged / "History.sqlite")) as db, db:
                assert db.execute(f"UPDATE {OPERATION} SET ZPREPAREDMANIFEST=? WHERE ZCOMMANDID=?",
                                  (altered,COMMAND)).rowcount == 1
            results["preparedManifestDamage"][name] = pending_damage(exe,damaged)

    resources = root / "resource-pages"
    resources.mkdir()
    parity.run(exe,"resource-crash-acceptance",resources,78)
    results["paginatedSharedObjectCounts"] = {"scopeCountsBeforeForeignPruneAfter":[2,7,4],
        "distinctObjectsInThreeStores":[3,1,0], "foreign":parity.run(exe,"resource-foreign",resources)}
    off = root / "recording-off"
    off.mkdir()
    parity.run(exe,"off-crash-acceptance",off,78)
    before = inspect(layout,off)
    assert before["stage"] == "acceptancePending" and before["inputRows"] > 0
    assert len(before["effects"]) == (2 if layout == "manifest" else 0)
    host = parity.digest(off / "host.json")
    recovered = parity.run(exe,"off-reopen",off)
    after = inspect(layout,off)
    assert parity.digest(off / "host.json") == host
    assert after["inputRows"] == 0 and not after["effects"] and after["stage"] is None
    with snapshot(off) as db:
        assert db.execute("SELECT ZCOMMANDID FROM ZHISTORYRETIREDCOMMANDRECORD").fetchall() == [(COMMAND,)]
    results["recordingOffInterrupted"] = {"pending":before,"final":after,"reopen":recovered,"hostBeforeAndAfterSHA256":host}
    return results, pending


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--arm",nargs=3,action="append",required=True,metavar=("LABEL","members|manifest","DEBUG_PRODUCTS"))
    cli.add_argument("--published-pending",type=Path)
    cli.add_argument("--output",type=Path,required=True)
    args = cli.parse_args()
    results = {"compatibleReaders":{}, "driverSHA256":parity.digest(Path(__file__)),"sharedDriverSHA256":parity.digest(Path(parity.__file__)),
               "arms":{},"crossFormatRefusals":{},"safetyFailures":[]}
    with tempfile.TemporaryDirectory(prefix="undokit-cd-recovery-") as tmp:
        exes = {}
        pending = {}
        models = {}
        physical_versions = {}
        for label,shape,product_dir in args.arm:
            assert shape in ("members","manifest") and label not in exes
            products = Path(product_dir).resolve()
            root = Path(tmp) / label
            root.mkdir()
            exes[label], sources = parity.build("staged",products,root)
            models[label] = parity.files(products / "UndoKit_UndoKit.bundle" / "Contents/Resources/History.momd")
            common = parity.check("staged",{"staged":exes[label]},root,args.published_pending,
                                  inspect_store=lambda _,f:inspect(shape,f))
            extra,pending[label] = extra_cases(shape,exes[label],root)
            with snapshot(pending[label]) as db:
                metadata = db.execute("SELECT Z_PLIST FROM Z_METADATA").fetchone()[0]
                versions = plistlib.loads(metadata)["NSStoreModelVersionHashes"]
                physical_versions[label] = {k:v.hex() for k,v in versions.items()}
            results["arms"][label] = {"entityHashes":physical_versions[label],"shape":shape,"sourcesSHA256":sources, "modelFiles":models[label],
                             "librarySHA256":parity.digest(products / "libUndoKit.dylib"),"common":common,"additional":extra}
            for kind, checks in [("publishedCorruption",common["publishedCorruption"]),
                                 ("pendingBinding",extra["pendingBinding"]),("publishedBinding",extra["publishedBinding"]),
                                 ("preparedManifestDamage",extra.get("preparedManifestDamage",{}))]:
                results["safetyFailures"].extend(f"{label}/{kind}/{test}" for test,r in checks.items() if not r["safeRefusal"])
        for source, fixture in pending.items():
            for dest, exe in exes.items():
                if source == dest:
                    continue
                copy = shutil.copytree(fixture,Path(tmp)/(source+"-to-"+dest))
                if physical_versions[source] == physical_versions[dest]:
                    host = parity.digest(copy / "host.json")
                    outcome = parity.run(exe,"recover",copy)
                    assert parity.digest(copy / "host.json") == host
                    results["compatibleReaders"][source+"To"+dest] = {
                        "recovery":outcome,"traversal":parity.run(exe,"traverse",copy)}
                    continue
                results["crossFormatRefusals"][source+"To"+dest] = parity.refusal(exe,"refuse-format",copy)
    args.output.write_text(json.dumps(results,indent=2)+"\n")
    if results["safetyFailures"]:
        raise SystemExit("Unsafe outcomes: " + ", ".join(results["safetyFailures"]))


if __name__ == "__main__":
    main()
