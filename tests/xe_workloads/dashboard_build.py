"""CPU-only. Build the complete dashboard, edit a temporary copy and recover."""
import argparse
from contextlib import nullcontext
import json
import os
from pathlib import Path
import runpy
import subprocess as sp
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
builder = runpy.run_path(str(ROOT/"scripts/xe_incremental.py"))
build, sources, check, digest = (builder[k] for k in ("build","sources","check","digest"))


def exercise(folder, *, paired=False, measure=None):
    original = ROOT / builder["CONTROL"]
    swift, saved = sources(original)
    source = folder / builder["CONTROL"]
    cache = folder/"out"
    source.mkdir(parents=True)
    for name in saved:
        f = source/name
        f.parent.mkdir(parents=True,exist_ok=True)
        f.write_bytes((original/name).read_bytes())
    check(sources(source) == (swift,saved), "incomplete temporary copy")
    results = []
    baseline = {}
    all_inputs = {Path(name).name for name in (*swift, *builder["NATIVE"])}
    object_names = {name+".o" for name in all_inputs}
    markers = {"ScreenDimming.swift": b"Mirror group",
               "Topology.cpp": b'Hybrid P/E N/A | HFI N/A | ITD N/A"'}
    prefixes = {name: (b"WS05-NATIVE " if name.endswith(".cpp") else b"WS05-SWIFT ")
                for name in markers}

    def trial(phase, changed, expected):
        if phase == "clean":
            expected = all_inputs
        inputs = saved.copy()
        for name in changed:
            raw = (original/name).read_bytes()
            inputs[name] = digest(raw.replace(markers[name], prefixes[name]+markers[name], 1))
        check(sources(source) == (swift, inputs), f"{phase} unexpected source edit")
        incremental = run(phase, changed, expected, inputs, full=False)
        if paired and expected and phase != "clean":
            rebuilt = run(phase, changed, all_inputs, inputs, full=True)
            check(incremental == rebuilt, f"{phase} full rebuild differs")

    def run(phase, changed, expected, inputs, *, full):
        lookups = []
        needle = b"XeControl"
        wanted = b"".join(f"{name}:{i}:".encode()+line+b"\n"
                          for name in swift
                          for i,line in enumerate((source/name).read_bytes().split(b"\n"),1)
                          if needle in line)
        check(wanted,"missing project matches")

        def search(child, start):
            while child.poll() is None and time.monotonic_ns() - start < 120*10**9:
                t = time.monotonic_ns()
                actual = sp.check_output(["/usr/bin/grep", "-FnH", needle, *swift], cwd=source,
                                         env={"PATH":"/usr/bin:/bin", "LC_ALL":"C"},timeout=5)
                elapsed = time.monotonic_ns()-t
                active = child.poll() is None
                check(actual == wanted, "lookup mismatch")
                lookups.append([t-start,elapsed,active])
                try:
                    child.wait(timeout=.1 if paired else .25)
                except sp.TimeoutExpired:
                    continue

        metrics = {}
        with measure(metrics) if measure is not None else nullcontext():
            row = build(source,cache,search,rebuild=True) if full else build(source,cache,search)
        check(sources(source) == (swift, inputs) and sources(original) == (swift, saved)
              and row["sources"] == builder["key"](inputs), f"{phase} source mismatch")
        check(row["target"]=="x86_64-apple-macos14.0", "wrong architecture")
        link = (cache/"XeControl.link").read_bytes()
        check(not os.access(cache/"XeControl.link", os.X_OK) and digest(link)==row["linkHash"],"bad output")
        files = {p.name:p.read_bytes() for p in cache.glob("*.o")}
        check(files.keys() == object_names, "incomplete object set")
        for name, prefix in prefixes.items():
            count = int(name in changed)
            check(link.count(prefix) == files[name+".o"].count(prefix) == count,
                  f"{phase} unexpected edit marker in {name}")
        check(sorted(row["rebuilt"]) == sorted(expected) and row["linked"] == bool(expected),
              f"{phase} rebuild: {row['rebuilt']}")
        if phase=="clean":
            baseline.update(files)
            symbols = sp.check_output(["/usr/bin/xcrun","nm","-U",cache/"XeControl.link"],timeout=10)
            check(b" T _main\n" in symbols and b" T _xeTopology\n" in symbols,"linkage")
        different={name for name,value in files.items() if baseline.get(name)!=value}
        check(different=={name+".o" for name in changed}, f"{phase} changed objects: {different}")
        if not changed and results:
            check(row["linkHash"]==results[0]["linkHash"],"link not restored")
        if expected:
            check(any(active for _,_,active in lookups), "no search overlapped compiler")
        if paired:
            row["full"] = full
        results.append(dict(phase=phase, queries=lookups, matches=wanted.count(b"\n"),
                            changed=sorted(different), **row, **metrics))
        return files, link

    trial("clean",set(),set())
    trial("no-op",set(),set())
    changed=set()
    for name, anchor in markers.items():
        path=source/name
        raw=path.read_bytes()
        check(raw.count(anchor)==1 and prefixes[name] not in raw,"ambiguous edit marker")
        path.write_bytes(raw.replace(anchor,prefixes[name]+anchor,1))
        changed.add(name)
        trial(name,changed,{name})
    for name in markers:
        (source/name).write_bytes((original/name).read_bytes())
    trial("restore",set(),set(markers))
    trial("warm",set(),set())
    # Verify a changed cache object cannot qualify for a no-op build.
    touched=cache/"Topology.cpp.o"
    touched.write_bytes(touched.read_bytes()[:-1])
    try:
        build(source,cache)
    except ValueError as e:
        check("changed cache" in str(e), "unexpected rejection")
    else:
        raise AssertionError("accepted a truncated object")
    check(sources(original)==sources(source)==(swift,saved),"source changed")
    return dict(editedCopy=True, launched=False, guiMeasured=False, energyMeasured=False,
                acceptedWS05=False, damagedObjectRejected=True, results=results)


if __name__=="__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--paired", action="store_true",
                        help="also force a full rebuild after each edit and compare every byte")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        print(json.dumps(exercise(Path(temp).resolve(), paired=args.paired),sort_keys=True))
