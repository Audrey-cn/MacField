"""Check OpenCore templates and prevent raw hardware evidence entering a release."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SAFE = {
    "SystemSerialNumber": "FILL_ME_IN",
    "MLB": "FILL_ME_IN_WITH_GENSMBIOS",
    "SystemUUID": "00000000-0000-0000-0000-000000000000",
    "ROM": bytes(6),
}


class UniqueDictionary(dict):
    # plistlib otherwise silently keeps the final value of duplicate XML keys.
    def __setitem__(self, key, value):
        if key in self:
            raise ValueError("duplicate key")
        super().__setitem__(key, value)


def parse(raw):
    config = plistlib.loads(raw, dict_type=UniqueDictionary)
    if not isinstance(config["Kernel"]["Add"], list):
        raise ValueError("invalid OpenCore config")
    generic = config["PlatformInfo"]["Generic"]
    if not isinstance(generic, dict) or SAFE.keys() - generic.keys():
        raise ValueError("missing identity fields")
    # Manual OpenCore configurations may duplicate identity data outside Generic.
    # Refuse those copies until the owner reviews them, including in --fix mode.
    for group in ("SMBIOS", "DataHub", "PlatformNVRAM"):
        values = config["PlatformInfo"].get(group, {})
        if set(values) & (set(SAFE) | {"BoardSerialNumber", "ChassisSerialNumber"}):
            raise ValueError("unexpected identity source")
    for values in config.get("NVRAM", {}).get("Add", {}).values():
        if set(values) & (set(SAFE) | {"SSN", "HW_SSN", "HW_MLB", "HW_ROM", "system-id"}):
            raise ValueError("unexpected NVRAM identity source")
    return config, generic


def check(path, fix=False):
    path = Path(os.path.abspath(path))
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError("expected a regular, unlinked file")
    raw = path.read_bytes()
    config, identity = parse(raw)
    fields = [key for key in SAFE if identity[key] != SAFE[key]]
    if not fields or not fix:
        return fields
    meta = path.stat()
    if meta.st_nlink != 1 or path.is_mount():
        raise ValueError("not an isolated template")
    identity.update(SAFE)
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    updated = plistlib.dumps(config, fmt=fmt, sort_keys=False)
    if parse(updated)[0] != config:
        raise ValueError("round trip failed")
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as target:
        tmp = Path(target.name)
        try:
            target.write(updated)
            target.flush()
            os.fsync(target.fileno())
            os.chmod(tmp, stat.S_IMODE(meta.st_mode))
            if path.read_bytes() != raw:
                raise ValueError("concurrent change")
            os.replace(tmp, path)
        finally:
            if tmp.exists():
                tmp.unlink()
    return check(path)


def inventory():
    paths = subprocess.check_output(
        ["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        stderr=subprocess.DEVNULL,
    )
    for name in sorted(set(paths.split(b"\0")) - {b""}):
        yield ROOT / os.fsdecode(name)


def template(path):
    # Includes config.plist.full-xe, config.old.plist, .config.plist.bak
    # and arbitrary renamed XML/binary OpenCore plists.
    if re.search(r"config[^/]*\.plist", path.name, re.I):
        return True
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as source:
        header = source.read(512)
        if not header.lstrip(b"\xef\xbb\xbf \r\t\n").startswith((b"<?xml", b"<plist", b"bplist", b"<!DOCTYPE")):
            return False
        raw = header + source.read()
    return b"PlatformInfo" in raw or b"SystemSerialNumber" in raw


def hygiene(path):
    # Scan tracked filenames without relying on GNU grep or newline delimiters.
    name = path.relative_to(ROOT).as_posix().lower()
    if not path.exists() and not path.is_symlink():
        # git ls-files includes pending working-tree deletions.
        return None
    if (name.endswith((".key", ".p12", ".pem", ".pfx", ".cer", ".crt", ".bin", "kern_huc_fw_blobs.hpp"))
            or "xemetal3ca" in name or "appleinteltglgraphicsmtldriver" in name
            or (name + "/").startswith("machines/z690-13900-rpl/efi/efi/oc/kexts/whateverxe.kext/")):
        return "forbidden private or locally built artifact"
    if not re.search(r"(?:^|/)evidence(?:-[^/]*)?/", name) and path.stem.upper() != "MSDM":
        return None
    if path.is_symlink() or not path.is_file():
        return "unreadable evidence"
    data = path.read_bytes()
    if data.startswith(b"MSDM") or path.stem.upper() == "MSDM":
        if not data.startswith(b"MSDM") or len(data) != 85 or data[56:] != b"_" * 29 or sum(data) % 256:
            return "unredacted licensing table"
    if re.search(rb"(?:[A-Z0-9]{5}-){4}[A-Z0-9]{5}", data):
        return "product key pattern"
    if re.search(rb"(?im)(?:OC: Setting (?:HW_)?(?:SSN|ROM|MLB|system-id) |"
                 rb"SerialNumber: (?=[A-Za-z0-9]{10,})|^[ \t]*(?:UUID|Serial ?Number|Display Serial Number|MacAddress)[ \t]*:[ \t]*)"
                 rb"(?!\[REDACTED\])[^\s]", data):
        return "hardware identifier in evidence"
    if re.search(rb"(?i)\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b", data):
        return "network address in evidence"
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--check", action="store_true")
    group.add_argument("--hygiene", action="store_true", help="check repository artifacts and evidence")
    group.add_argument("--fix", action="store_true", help="sanitize explicit template copies in place")
    parser.add_argument("paths", nargs="*", type=Path)
    opts = parser.parse_args()
    if opts.fix and not opts.paths:
        parser.error("--fix requires explicit template copies")
    if opts.hygiene and opts.paths:
        parser.error("--hygiene checks the entire checkout")
    checked = failures = 0
    for path in opts.paths or inventory():
        try:
            if opts.hygiene:
                problem = hygiene(path)
            else:
                if not opts.paths and not template(path):
                    continue
                problem = ", ".join(check(path, opts.fix))
            checked += 1
        except Exception as exc:
            # Paths and field names only. Plist parser messages may contain secrets.
            problem = type(exc).__name__
        if problem:
            print(f"[FAIL] {str(path)!r} ({problem})", file=sys.stderr)
            failures += 1
    if not checked:
        print("[FAIL] no files verified", file=sys.stderr)
        return 1
    print(f"Verified {checked} {'artifacts' if opts.hygiene else 'templates'}, {failures} failures")
    return int(failures != 0)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"[FAIL] repository inventory unavailable ({type(exc).__name__})", file=sys.stderr)
        sys.exit(1)
