#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

"""Compare the two experimental engines' observable recovery behavior on fresh subprocesses."""

import argparse
from contextlib import closing
import hashlib
import json
import plistlib
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
SOURCES = HERE.parent / "Sources/Bakeoff"
MAIN = "CAFEFFFF-0000-4000-8000-000000000002"
COMMAND = "CAFEFFFF-0000-4000-8000-00000000000A"
FAMILY = "\ufeffe\u0301\0undo-🍎".encode()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def files(directory):
    return {str(p.relative_to(directory)): digest(p) for p in sorted(directory.rglob("*")) if p.is_file()}


def build(layout, products, directory):
    root = directory / layout
    root.mkdir()
    (root / "UndoKit_UndoKit.bundle").symlink_to(products / "UndoKit_UndoKit.bundle", target_is_directory=True)
    executable = root / "StorageParityProbe"
    sources = [HERE / "ParityHost.swift", HERE / "StorageParityProbe.swift"]
    flags = ["-D", "DEBUG"]
    if layout == "direct":
        flags.extend(["-D", "DIRECT_ENGINE_PARITY"])
        sources.extend([SOURCES / "SQLite.swift", SOURCES / "Fixture.swift"])
        sources.extend(sorted(p for p in SOURCES.glob("Direct*.swift") if p.name != "DirectHistory.swift"))
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", *flags,
                    "-module-cache-path", directory / "module-cache", "-I", products, "-L", products,
                    "-Xlinker", "-rpath", "-Xlinker", products, "-lUndoKit", *sources, "-o", executable], check=True)
    return executable, {p.name: digest(p) for p in sources}


def run(exe, phase, fixture, expected=0):
    proc = subprocess.run([exe, phase, fixture], capture_output=True, text=True, timeout=40)
    if proc.returncode != expected:
        raise RuntimeError(f"{exe.parent.name}/{phase} {fixture.name}: expected {expected}, got {proc.returncode}\n{proc.stderr[:1800]}")
    if expected:
        return {"exitCode": proc.returncode}
    result = json.loads(proc.stdout)
    assert result["verified"], result
    return result


def inspect(layout, fixture):
    # Even read-only SQLite can create/change an SHM sidecar. Inspect disposable snapshots.
    with tempfile.TemporaryDirectory(dir=fixture.parent) as tmp:
        copy = Path(tmp) / "snapshot"
        shutil.copytree(fixture, copy)
        with closing(sqlite3.connect((copy / "History.sqlite").as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
            if layout == "staged":
                pk, stage = db.execute("SELECT Z_PK,ZSTAGE FROM ZHISTORYOPERATIONRECORD WHERE ZCOMMANDID=?", (COMMAND,)).fetchone()
                effects = list(db.execute("""SELECT Z_PK,Z_OPT,ZORDINAL,ZMEMBERID,ZUNDOFAMILY,ZUNDOVERSION,ZUNDOPAYLOAD,
                                             ZREDOFAMILY,ZREDOVERSION,ZREDOPAYLOAD,ZUNDODIGEST,ZREDODIGEST
                                             FROM ZHISTORYACTIONRECORD WHERE ZGROUP=? ORDER BY ZORDINAL""", (pk,)))
                if effects:
                    assert [(r[2],r[4],r[5],r[6],r[7],r[8],r[9]) for r in effects] == [
                        (0,FAMILY,9,b"0",FAMILY,9,b"4"), (1,FAMILY,9,b"4",FAMILY,9,b"7")]
                return {"stage":stage, "inputRows":db.execute("SELECT COUNT(*) FROM ZHISTORYMEMBERRECORD").fetchone()[0],
                        "effects":[[v.hex() if isinstance(v, bytes) else v for v in r] for r in effects]}
            seq, stage = db.execute("SELECT seq,stage FROM op WHERE scope=? AND command=?", (MAIN,COMMAND)).fetchone()
            evidence = list(db.execute("SELECT rowid,role,body,digest FROM evidence WHERE scope=? AND seq=?", (MAIN,seq)))
            return {"stage":stage,"inputRows":sum(role == "input" for _,role,_,_ in evidence),
                    "effects":[[pk, len(body), hashlib.sha256(body).hexdigest(), check.hex()]
                               for pk,role,body,check in evidence if role == "effect"]}


def refusal(exe, phase, fixture):
    before = files(fixture)
    result = run(exe, phase, fixture)
    after = files(fixture)
    assert after == before, (phase, {k for k in before.keys() | after.keys() if before.get(k) != after.get(k)})
    return {"response":result, "allFilesBeforeAndAfterSHA256":before}


def corrupt(layout, exe, pending):
    if layout == "staged":
        table = "ZHISTORYACTIONRECORD"
        condition = " WHERE ZORDINAL=0"
        changes = {"missing":f"DELETE FROM {table}{condition}",
                   "body":f"UPDATE {table} SET ZUNDOPAYLOAD=x'FF'{condition}",
                   "digest":f"UPDATE {table} SET ZREDODIGEST=x'FF'{condition}",
                   "ordinal":f"UPDATE {table} SET ZORDINAL=9{condition}"}
    else:
        condition = " WHERE role='effect'"
        changes = {"missing":"DELETE FROM evidence"+condition,
                   "body":"UPDATE evidence SET body=zeroblob(length(body))"+condition,
                   "digest":"UPDATE evidence SET digest=zeroblob(length(digest))"+condition,
                   "memberCount":"UPDATE op SET memberCount=memberCount+1 WHERE stage='acceptancePending'"}
    results = {}
    for name, change in changes.items():
        fixture = shutil.copytree(pending, pending.parent / ("damage-"+name))
        with closing(sqlite3.connect(fixture / "History.sqlite")) as db, db:
            assert db.execute(change).rowcount == 1
        host = digest(fixture / "host.json")
        results[name] = {"damage":change, "attempts":[run(exe, "corrupt", fixture), run(exe, "corrupt", fixture)]}
        assert digest(fixture / "host.json") == host
        with closing(sqlite3.connect(fixture / "History.sqlite")) as db:
            query = "SELECT ZSTAGE FROM ZHISTORYOPERATIONRECORD" if layout == "staged" else "SELECT stage FROM op"
            assert db.execute(query).fetchall() == [("acceptancePending",)]
        results[name]["hostBeforeAndAfterSHA256"] = host
    return results


def committed_corruption(layout, exe, accepted):
    if layout == "staged":
        table = "ZHISTORYACTIONRECORD"
        target = " WHERE ZGROUP=(SELECT Z_PK FROM ZHISTORYOPERATIONRECORD WHERE ZCOMMANDID=?) AND ZORDINAL=0"
        damage = {"missing": (f"DELETE FROM {table}"+target,(COMMAND,)),
                  "ordinal": (f"UPDATE {table} SET ZORDINAL=4"+target,(COMMAND,)),
                  "swapOrdinals": (f"UPDATE {table} SET ZORDINAL=1-ZORDINAL "
                                   "WHERE ZGROUP=(SELECT Z_PK FROM ZHISTORYOPERATIONRECORD WHERE ZCOMMANDID=?)",(COMMAND,)),
                  "inverse": (f"UPDATE {table} SET ZUNDOPAYLOAD=x'39'"+target,(COMMAND,))}
    else:
        target = " WHERE scope=? AND seq=1 AND role='effect'"
        damage = {"missing":("DELETE FROM evidence"+target,(MAIN,)),
                  "memberCount":("UPDATE op SET memberCount=1 WHERE command=?",(COMMAND,)),
                  "inverse":("UPDATE evidence SET body=zeroblob(length(body))"+target,(MAIN,))}
    if layout == "direct":
        damage["ordinal"] = ("reverse encoded effect array, retaining original digest",(MAIN,))
    results = {}
    for name, (change, args) in damage.items():
        copy = shutil.copytree(accepted,accepted.parent / ("damage-published-"+name))
        with closing(sqlite3.connect(copy / "History.sqlite")) as db, db:
            if layout == "direct" and name == "ordinal":
                target = " WHERE scope=? AND seq=1 AND role='effect'"
                body = db.execute("SELECT body FROM evidence"+target,args).fetchone()[0]
                effects = plistlib.loads(body)
                assert len(effects) == 2
                altered = plistlib.dumps(list(reversed(effects)),fmt=plistlib.FMT_BINARY)
                assert db.execute("UPDATE evidence SET body=?"+target,(altered,*args)).rowcount == 1
            else:
                assert db.execute(change,args).rowcount == (2 if name == "swapOrdinals" else 1)
        path = copy / "host.json"
        before = json.loads(path.read_bytes())
        before_hash = digest(path)
        observed = run(exe,"probe-damaged-undo",copy)
        after = json.loads(path.read_bytes())
        results[name] = {**observed, "damage": change, "beforeValue":before["value"],
                         "membersInOriginalOrder":before["receipts"][0]["members"],
                         "newReceipts":after["receipts"][len(before["receipts"]):],
                         "hostBeforeSHA256":before_hash,"hostAfterSHA256":digest(path)}
    return results


def writer_lock(exe, fixture):
    fixture.mkdir()
    with subprocess.Popen([exe, "owner", fixture], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as owner:
        try:
            deadline = time.monotonic() + 30
            while not (fixture / "paused").exists():
                if owner.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("owner did not reach the delivery boundary")
                time.sleep(0.01)
            contender = refusal(exe, "busy", fixture)
        finally:
            (fixture / "resume").touch()
        stdout, stderr = owner.communicate(timeout=30)
        assert owner.returncode == 0, stderr[:1500]
    return {"contender":contender, "owner":json.loads(stdout), "freshOwner":run(exe,"recover",fixture)}


def check(layout, exes, root, published, *, inspect_store=inspect):
    exe = exes[layout]
    directory = root / (layout+"-fixtures")
    directory.mkdir()
    def fixture(name):
        p = directory / name
        p.mkdir()
        return p
    results = {}
    first = fixture("domain-commit")
    host_exit = run(exe,"crash-host",first,77)
    before = inspect_store(layout,first)
    assert before["stage"] == "deliveryStarted" and not before["effects"] and before["inputRows"] > 0
    host = digest(first / "host.json")
    results["exitAfterDomainCommit"] = {"interruption":host_exit, "pending":before,
        "withoutOutcome":run(exe,"suspended",first),"withOutcome":run(exe,"recover-from-host",first)}
    assert digest(first / "host.json") == host
    results["exitAfterDomainCommit"]["traversal"] = run(exe,"traverse",first)

    pending = fixture("accepted-evidence")
    stage_exit = run(exe,"crash-acceptance",pending,78)
    assert (pending / "History.sqlite-wal").stat().st_size > 0
    before = inspect_store(layout,pending)
    assert before["stage"] == "acceptancePending" and before["effects"] and before["inputRows"] > 0
    results["pendingCorruption"] = corrupt(layout,exe,pending)
    for other, reader in exes.items():
        if other == layout:
            continue
        wrong = shutil.copytree(pending,directory / ("wrong-reader-"+other))
        results["wrongFormatReader"] = refusal(reader,"refuse-format",wrong)
    if published:
        wrong = shutil.copytree(published,directory / "published-020")
        results["published020"] = refusal(exe,"refuse-published",wrong)
    host = digest(pending / "host.json")
    foreign = run(exe,"foreign-prune",pending)
    ready = run(exe,"recover",pending)
    after = inspect_store(layout,pending)
    assert after["stage"] == "accepted" and after["effects"] == before["effects"] and after["inputRows"] == 0
    assert digest(pending / "host.json") == host
    results["publishedCorruption"] = committed_corruption(layout,exe,pending)
    results["exitAfterAcceptedEvidence"] = {"interruption":stage_exit,"pending":before,"foreignScopePruning":foreign,
        "recoveryWithIdentitiesOnly":ready,"final":after,"hostBeforeAndAfterSHA256":host,"traversal":run(exe,"traverse",pending)}

    for first_phase, second in [("reject","reject-reopen"),("off","off-reopen"),("unknown","recover-from-host"),("prune","retry-pruned")]:
        p = fixture(first_phase)
        results[first_phase] = [run(exe,first_phase,p), run(exe,second,p)]
    for mode in ["equalTip","missing","extra"]:
        wrong = shutil.copytree(directory / "prune",directory / mode)
        host = wrong / "host.json"
        obj = json.loads(host.read_bytes())
        receipts = obj["receipts"]
        if mode == "equalTip":
            receipts[2]["command"] = "10000000-0000-4000-8000-000000000000"
        elif mode == "missing":
            del receipts[2]
        else:
            receipts.append(dict(receipts[2],command="10000000-0000-4000-8000-000000000000",sequence=42))
        host.write_text(json.dumps(obj))
        results[mode+"Admission"] = refusal(exe,"refuse",wrong)

    p = fixture("replacement")
    run(exe,"seed",p)
    local = (p / "host.json").read_bytes()
    remote = shutil.copytree(p,directory / "remote")
    run(exe,"fork",remote)
    replacement = (remote / "host.json").read_bytes()
    (p / "incoming.json").write_bytes(replacement)
    results["saveBoundary"] = {"duringDelivery":run(exe,"race",p),"refusal":refusal(exe,"refuse",p)}
    assert (p / "host.json").read_bytes() == replacement
    (p / "host.json").write_bytes(local)
    results["saveBoundary"]["restoreLocalWithoutOutcome"] = run(exe,"race-cold",p)
    assert (p / "host.json").read_bytes() == local
    results["concurrentWriter"] = writer_lock(exe,directory / "locked")
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staged-products",type=Path,required=True,help="Debug build products including libUndoKit.dylib and staged resource bundle")
    parser.add_argument("--published-pending",type=Path,help="untouched 0.2.0 AcceptedEffectsProbe crash fixture")
    parser.add_argument("--layout",choices=["both","staged","direct"],default="both")
    parser.add_argument("--published-corruption-only",action="store_true",help="exercise committed group damage on its own")
    parser.add_argument("--output",type=Path,required=True)
    args = parser.parse_args()
    layouts = ["staged","direct"] if args.layout == "both" else [args.layout]
    products = args.staged_products.resolve()
    evidence = {"driverSHA256":digest(Path(__file__)),
                "debugLibrarySHA256":digest(products / "libUndoKit.dylib"),
                "publishedPendingSupplied":bool(args.published_pending),"sourceHashes":{},"suites":{}}
    with tempfile.TemporaryDirectory(prefix="undokit-engine-parity-") as tmp:
        root = Path(tmp)
        exes = {}
        for layout in layouts:
            exes[layout], evidence["sourceHashes"][layout] = build(layout,products,root)
        for layout in layouts:
            if args.published_corruption_only:
                reference = root / (layout+"-fixtures")
                reference.mkdir()
                accepted = reference / "accepted"
                accepted.mkdir()
                run(exes[layout],"crash-acceptance",accepted,78)
                run(exes[layout],"recover",accepted)
                evidence["suites"][layout] = {"publishedCorruption":committed_corruption(layout,exes[layout],accepted)}
            else:
                evidence["suites"][layout] = check(layout,exes,root,args.published_pending)
    failures = [f"{layout}/publishedCorruption/{fault}" for layout,suite in evidence["suites"].items()
                for fault,result in suite["publishedCorruption"].items() if not result["safeRefusal"]]
    evidence["safetyFailures"] = failures
    args.output.write_text(json.dumps(evidence,indent=2)+"\n")
    if failures:
        raise SystemExit("Unsafe outcomes: " + ", ".join(failures))


if __name__ == "__main__":
    main()
