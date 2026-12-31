#!/usr/bin/env python3
"""Compare a Z690 source template, staged driver or running host to the tested profile."""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path
import re
import struct
import sys
import uuid

ROOT = Path(__file__).resolve().parents[3]
PATCH = ROOT / "patches/whateverxe"
REF = json.loads((PATCH / "z690.json").read_text())
OC = ROOT / "machines/z690-13900-rpl/efi/EFI/OC"
APPLE = "7C436110-AB2A-4BBB-A880-FE41995C9F82"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def flags(value):
    args = set(value.split())
    missing = set(REF["flags"]) - args
    require(not missing, "Required flags missing: " + ", ".join(sorted(missing)))
    require(not args.intersection({"-ctrsmt", "-wex-vram-12g", "-liluoff"}),
            "Incompatible legacy flags")


def config(folder):
    cfg = plistlib.loads((folder / "config.plist").read_bytes())
    items = [e for e in cfg["Kernel"]["Add"] if e["Enabled"] is True]
    names = [Path(e["BundlePath"]).name.lower() for e in items]
    require(names.count("whateverxe.kext") == names.count("lilu.kext") == 1 and
            names.index("lilu.kext") < names.index("whateverxe.kext"), "Expected Lilu followed by WhateverXe")
    require(not {"whatevergreen.kext", "cputopologyrebuild.kext"}.intersection(names),
            "Conflicting graphics or CPU plugin enabled")
    for name in ("WhateverXe", "Lilu"):
        e = items[names.index(name.lower()+".kext")]
        require(e["BundlePath"] == name+".kext" and e["ExecutablePath"] == "Contents/MacOS/"+name
                and e["PlistPath"] == "Contents/Info.plist" and e["Arch"] in ("Any", "x86_64"),
                "Unexpected "+name+" paths or architecture")
        for key in ("MinKernel", "MaxKernel"):
            if e.get(key):
                bound = tuple(map(int, e[key].split(".")))
                require(bound <= (25, 6, 0) if key == "MinKernel" else bound >= (25, 6, 0),
                        "Kernel bounds exclude reference Darwin")
    flags(cfg["NVRAM"]["Add"][APPLE]["boot-args"])


def bundle(path):
    for name,key in [("Info.plist", "plist_sha256"), ("MacOS/WhateverXe", "binary_sha256")]:
        file = path / "Contents" / name
        require(file.resolve() == file.absolute(), "Unexpected symlink in bundle")
        data = file.read_bytes()
        if key == "plist_sha256":
            require(sha(data) == REF[key], "Different WhateverXe Info.plist")
    require(data[:4] == bytes.fromhex("cffaedfe"), "Expected thin Mach-O 64")
    offset = 32
    starts = []
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        cmd, size = struct.unpack_from("<II", data, offset)
        require(8 <= size <= len(data)-offset, "Bad load command")
        if cmd == 27 and size == 24:
            starts.append(offset+8)
        offset += size
    require(len(starts) == 1, "Expected a single LC_UUID")
    start = starts[0]
    build = str(uuid.UUID(bytes=data[start:start+16])).upper()
    require(sha(data[:start]+bytes(16)+data[start+16:]) == REF["uuid_zeroed_sha256"],
            "Build mismatch. Do not deploy this WhateverXe binary.")
    exact = sha(data) == REF["binary_sha256"]
    print("Exact reference binary" if exact else "Rebuild differs only in LC_UUID", build)
    return build


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--oc", type=Path, help="staged OC directory including WhateverXe")
    group.add_argument("--kext", type=Path, help="check a private WhateverXe.kext")
    a = parser.parse_args()
    if not a.oc and not a.kext:
        for filename, digest in REF["inputs"].items():
            require(sha((PATCH / filename).read_bytes()) == digest, "Source drift: "+filename)
        config(OC)
        print("Source inputs and template match. Template alone is not bootable.")
    else:
        if a.oc:
            config(a.oc)
        bundle((a.kext or a.oc / "Kexts/WhateverXe.kext").resolve())
if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, struct.error, plistlib.InvalidFileException) as exc:
        sys.exit("FAIL: " + (str(exc) if type(exc) is ValueError else type(exc).__name__))
