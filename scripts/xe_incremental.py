"""Compile and link the actual XeControl dashboard for Intel without running it.

Local macOS development only. No installation, signing, helpers, GPU
commands or executable launch. The normal release builder remains independent.
"""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CONTROL = Path("tools/XeControl")
HEADER = ("Topology.h", "StudioBridge.h", "../Metal3Bridge/Studio/Frame.h")
NATIVE = {
    "LANDesktop.mm": HEADER,
    "Topology.cpp": ("Topology.h", "AppBoundary.hpp"),
    "../Metal3Bridge/Studio/Frame.mm": (HEADER[2], "../Metal3Bridge/Render/Render.h",
                                      "../Metal3Bridge/ImageOps/ImageOps.h",
                                      "../Metal3Bridge/CompilerBridge/xe_pci.hpp"),
    "../Metal3Bridge/Render/Render.mm": ("../Metal3Bridge/Render/Render.h",),
    "../Metal3Bridge/ImageOps/ImageOps.mm": ("../Metal3Bridge/ImageOps/ImageOps.h",),
}
DEV = ("/Applications/Xcode.app/Contents/Developer"
       if Path("/Applications/Xcode.app/Contents/Developer").is_dir()
       else "/Library/Developer/CommandLineTools")
TARGET = "x86_64-apple-macos14.0"


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def key(data):
    return digest(json.dumps(data, sort_keys=True).encode())


def sources(directory):
    # Extract the actual release source lists without executing a build script.
    recipe = (directory/"build.sh").read_text()
    common = re.findall(r'"\$pins" ([\w. ]+) "\$\{entry\[@\]\}"', recipe)
    ui = re.findall(r'entry=\("\$studio/Studio.swift" -D XE_CONTROL -D XE_GUI -parse-as-library ([\w. ]+)\)', recipe)
    check(len(common) == len(ui) == 1, "review changed release source lists")
    names = common[0].split() + ui[0].split()
    check(all(re.fullmatch(r"\w+\.swift", n) for n in names) and len(names) == len(set(names))
          and {"ControlCenter.swift", "Capabilities.swift", "Hardware.swift"} <= set(names),
          "invalid dashboard input")
    swift = names + ["../Metal3Bridge/Studio/Studio.swift"]
    files = sorted({"build.sh", *swift, *HEADER, *NATIVE, *(h for headers in NATIVE.values() for h in headers)})
    hashes = {}
    for name in files:
        path = directory/name
        check(path.resolve(strict=True) == Path(os.path.abspath(path)) and path.is_file(),
              "expected regular project sources")
        hashes[name] = digest(path.read_bytes())
    return swift, hashes


def replace(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def prepare(work):
    check(work.is_absolute() and work.resolve() == work and ROOT not in (*work.parents, work),
          "use an absolute private cache path outside the checkout")
    try:
        work.mkdir(mode=0o700)
    except FileExistsError:
        pass
    info = work.lstat()
    check(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
          and stat.S_IMODE(info.st_mode) == 0o700, "private cache required")
    fd = os.open(work, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        check(os.path.samestat(os.fstat(fd), info), "cache changed")
        if not any(work.iterdir()):
            (work/"xe-dashboard-v1").write_text("CPU compile only\n")
        check((work/"xe-dashboard-v1").is_file() and not (work/"xe-dashboard-v1").is_symlink()
              and (work/"xe-dashboard-v1").read_text() == "CPU compile only\n", "not an XeControl cache")
        for f in work.iterdir():
            check(not f.is_symlink() and (f.is_dir() or f.stat().st_nlink == 1), "aliased output")
        return fd
    except BaseException:
        os.close(fd)
        raise


def build(source, work, on_wait=None, *, rebuild=False):
    check(sys.platform == "darwin" and platform.machine() in ("arm64", "x86_64") and os.getuid() != 0,
          "requires a local macOS host")
    lock = prepare(work)
    try:
        return _compile(source, work, on_wait, rebuild)
    finally:
        os.close(lock)


def _compile(source, work, on_wait, rebuild):
    start = time.monotonic_ns()
    swift, hashes = sources(source)
    env = dict(PATH="/usr/bin:/bin", DEVELOPER_DIR=DEV, LC_ALL="C", HOME=str(work), TMPDIR=str(work))

    def run(*args):
        with sp.Popen(["/usr/bin/xcrun", *args], cwd=source, env=env, stdout=sp.PIPE) as child:
            try:
                if on_wait and args[0] in ("swiftc", "clang++") and "-c" in args:
                    on_wait(child, start)
                output = child.communicate(timeout=150)[0]
                check(child.returncode == 0, "compiler failed")
                return output.decode().strip()
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()

    sdk = run("--show-sdk-path")
    compiler = run("swiftc", "--version")
    profile = key([str(source), sdk, run("--show-sdk-build-version"), compiler,
                   run("clang++", "--version"), digest(Path(__file__).read_bytes()), swift])
    record = work/"passed.json"
    prior = json.loads(record.read_bytes()) if record.exists() else {}
    if prior:
        check(prior["profile"] == profile, "project or toolchain changed, use a new cache")
        for file, stamp in prior["outputs"].items():
            check(Path(file).name == file and digest((work/file).read_bytes()) == stamp,
                  "changed cache output, use a new cache")
    else:
        if (work/"building").exists():
            # Never consume a half-written dependency graph. The app is not
            # installed here. Recreate this cache's own compile outputs only.
            (work/"master.priors").unlink(missing_ok=True)

    # Invalidate success before changing any cached compiler output.
    if prior:
        record.rename(work/"building")
    else:
        (work/"building").touch()

    def obj(name):
        return work/(Path(name).name + ".o")

    files = {s:{"object":str(obj(s)), "swift-dependencies":str(obj(s).with_suffix(".swiftdeps"))}
             for s in swift}
    files[""] = {"swift-dependencies":str(work/"master.swiftdeps")}
    mapping = work/"output-map.json"
    if not prior:
        replace(mapping, json.dumps(files).encode())
    # Native jobs compile from the same source set as build.sh. Record Clang's
    # project dependencies and stop if a future header is missing from our map.
    native = {}
    for name, headers in NATIVE.items():
        native[name] = key([hashes[n] for n in (name, *headers)])
        if prior and not rebuild and native[name] == prior["native"][name]:
            continue
        flags = ["-fobjc-arc"] if name.endswith(".mm") else []
        if name.startswith("../"):
            flags.append("-O2")
        dep = work/"native.d"
        run("clang++", "-arch", "x86_64", "-mmacosx-version-min=14.0", "-std=c++17",
            "-Wall", "-Wextra", "-Werror", *flags, "-MMD", "-MF", dep, "-MT", "xe",
            "-c", name, "-o", obj(name))
        deps = dep.read_text().replace("\\\n", " ").split()[1:]
        allowed = {(source/n).resolve() for n in (name, *headers)} | {(Path(sdk)/"SDKSettings.json").resolve()}
        check(deps and all((source/n).resolve() in allowed for n in deps), "new native dependency")
    before = {s:obj(s).stat().st_mtime_ns for s in swift if obj(s).exists()}
    bridge = key([hashes[name] for name in HEADER])
    # Keep the same driver arguments and module cache for a full comparison.
    # Dropping the build record makes Swift schedule every primary file.
    if rebuild or (prior and hashes["build.sh"] != prior["sources"]["build.sh"]):
        (work/"master.priors").unlink(missing_ok=True)
        for name in swift:
            obj(name).unlink(missing_ok=True)
            obj(name).with_suffix(".swiftdeps").unlink(missing_ok=True)
        before.clear()
    if rebuild or not prior or any(hashes[n] != prior["sources"][n] for n in (*swift, *HEADER, "build.sh")):
        run("swiftc", "-swift-version", "6", "-strict-concurrency=complete", "-warnings-as-errors",
            "-module-name", "XeControl", "-target", TARGET, "-parse-as-library", "-sdk", sdk,
            "-D", "XE_GUI", "-D", "XE_CONTROL", "-D", "XE_BRIDGE_" + bridge, "-module-cache-path", work/"modules",
            "-import-objc-header", "StudioBridge.h", "-j", "4", "-incremental",
            "-enable-batch-mode", "-enable-incremental-file-hashing",
            "-output-file-map", mapping, "-c", *swift)
    touched = [n for n in swift if obj(n).stat().st_mtime_ns != before.get(n)]
    check(not rebuild or len(touched) == len(swift), f"incomplete Swift rebuild: {len(touched)}")
    check(not prior or all(n in touched for n in swift if hashes[n] != prior["sources"][n]),
          "changed source skipped by compiler")
    objects = [obj(name) for name in (*swift, *NATIVE)]
    out = work/"XeControl.link"
    stamps = {o.name:digest(o.read_bytes()) for o in objects}
    link = rebuild or not prior or any(v != prior["outputs"][k] for k,v in stamps.items())
    if link:
        pending = work/"XeControl.pending"
        run("clang++", "-arch", "x86_64", "-mmacosx-version-min=14.0", *objects, "-framework",
            "IOKit", "-framework", "Metal", "-framework", "ImageIO", "-framework", "AppKit",
            "-framework", "Network", "-framework", "UserNotifications", "-framework", "ScreenCaptureKit",
            "-framework", "VideoToolbox", "-framework", "CoreMedia", "-framework", "AVFoundation",
            "-lz", "-L"+sdk+"/usr/lib/swift", "-lswiftCore", "-o", pending)
        pending.chmod(0o400)
        os.replace(pending, out)
    check(not out.stat().st_mode & 0o111 and run("lipo","-archs",out) == "x86_64",
          "expected non-executable Intel link result")
    check(sources(source) == (swift,hashes), "project changed while compiling")
    changed = [n for n,v in native.items() if rebuild or not prior or v != prior["native"][n]]
    extras = [out, mapping, work/"master.priors", *[obj(s).with_suffix(".swiftdeps") for s in swift]]
    stamps.update({o.name:digest(o.read_bytes()) for o in extras})
    result = dict(profile=profile, sources=hashes, outputs=stamps, native=native)
    replace(record, json.dumps(result, sort_keys=True).encode())
    (work/"building").unlink()
    return dict(target=TARGET, sources=key(hashes), swift=len(swift), native=len(NATIVE),
                rebuilt=[Path(n).name for n in (*touched,*changed)], linked=link, linkHash=stamps[out.name],
                elapsed_ms=(time.monotonic_ns()-start)/1e6)


if __name__ == "__main__":
    os.umask(0o077)
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache",type=Path)
    print(json.dumps(build(ROOT/CONTROL,parser.parse_args().cache),sort_keys=True))
