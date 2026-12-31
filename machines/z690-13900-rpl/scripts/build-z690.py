#!/usr/bin/env python3
"""Build outside Git from pinned local clones and user-supplied firmware. No downloads or ESP access."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
PATCH = ROOT / "patches/whateverxe"
REF = json.loads((PATCH / "z690.json").read_text())


def export(repo, revision, dest):
    dest.mkdir()
    with subprocess.Popen(["git", "-C", repo, "archive", revision], stdout=subprocess.PIPE) as proc:
        subprocess.run(["tar", "-xf", "-", "-C", dest], stdin=proc.stdout, check=True)
        if proc.wait():
            raise SystemExit("Pinned source revision not available")


def firmware(folder, dest):
    with dest.open("x") as h:
        h.write("#pragma once\n#include <stdint.h>\n#include <stddef.h>\n")
        for name, symbol in [("tgl_huc.bin","kTglHuCFW"), ("tgl_guc_70.bin","kTglGuC70FW")]:
            data = (folder / name).read_bytes()
            if hashlib.sha256(data).hexdigest() != REF["firmware"][name]:
                raise SystemExit("Firmware version mismatch: "+name)
            h.write(f"static constexpr size_t {symbol}Size = {len(data)}u;\n")
            h.write(f"static const uint8_t {symbol}[{len(data)}] = {{\n")
            for index in range(0,len(data),16):
                h.write("    "+", ".join(f"0x{x:02x}" for x in data[index:index+16])+",\n")
            h.write("};\n")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    for name in ("whateverxe","sdk","lilu","firmware","out"):
        cli.add_argument("--"+name, type=Path, required=True)
    a = cli.parse_args()
    os.umask(0o077)
    out = a.out.resolve()
    if out.exists() or ROOT in out.parents or any((p / ".git").exists() for p in out.parents):
        cli.error("Use a new private path outside all Git working trees")
    check = [sys.executable, str(Path(__file__).with_name("verify-z690.py"))]
    subprocess.run(check, check=True)
    out.mkdir(mode=0o700,parents=True)
    src = out/"source"
    export(a.whateverxe, REF["whateverxe"], src)
    export(a.sdk, REF["mac_kernel_sdk"], src/"MacKernelSDK")
    export(a.lilu, REF["lilu"], out/"lilu")
    resources = src/"Lilu.kext/Contents/Resources"
    resources.mkdir(parents=True)
    for name in ("Headers","Library"):
        shutil.copytree(out/"lilu/Lilu"/name, resources/name)
    for name in REF["inputs"]:
        if name.endswith(".hpp"):
            shutil.copyfile(PATCH/name,src/"WhateverXe"/name)
        else:
            subprocess.run(["git","apply",PATCH/name], cwd=src, check=True)
    firmware(a.firmware,src/"WhateverXe/kern_huc_fw_blobs.hpp")
    subprocess.run([sys.executable, "tools/build.py","--release"], cwd=src, check=True,
                   env=dict(os.environ,SOURCE_DATE_EPOCH=str(REF["source_date_epoch"])))
    driver = src/"build/WhateverXe.kext"
    subprocess.run(check+["--kext",str(driver)], check=True)
    print("Verified private build:", driver)
if __name__ == "__main__":
    main()
