"""Bounded, read-only OpenCore payload checks. No paths or plist values in results."""
import os
from pathlib import Path
import plistlib
import re
import stat
import struct
import sys


def _parts(value):
    if not isinstance(value, str) or len(value) > 1024 or ":" in value or "\0" in value:
        raise ValueError
    parts = value.replace("\\", "/").split("/")
    if len(parts) > 32 or any(p in ("", ".", "..") or p != p.strip() for p in parts):
        raise ValueError
    return parts


def _inspect(oc, parts, check, *, boot=False):
    # Open each component relative to a pinned directory, including the OC root.
    root = oc.absolute().parts
    if sys.platform == "darwin" and root[1:2] in (("var",), ("tmp",)):
        root = ("/", "private", *root[1:])
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    fd = os.open("/", flags | os.O_DIRECTORY)
    try:
        for name in (*root[1:], *parts[:-1]):
            if name == "..":
                raise ValueError
            child = os.open(name, flags | os.O_DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        name = parts[-1]
        if boot:
            # macOS and Linux checkouts can differ in case sensitivity.
            names = [n for n in os.listdir(fd) if n.lower() == name.lower()]
            if not names:
                raise FileNotFoundError
            if len(names) != 1:
                raise ValueError
            name, = names
        with os.fdopen(os.open(name, flags, dir_fd=fd), "rb") as stream:
            meta = os.fstat(stream.fileno())
            if not stat.S_ISREG(meta.st_mode):
                raise ValueError
            return check(stream, meta.st_size)
    finally:
        os.close(fd)


def inspect_boot(efi: Path):
    """Only check the fallback loader when the selection includes EFI/BOOT."""
    try:
        reason = _inspect(efi, ["BOOT", "BOOTx64.efi"], _efi, boot=True)
    except FileNotFoundError:
        reason = "missing"
    except (OSError, ValueError):
        reason = "unverified"
    except struct.error:
        reason = "invalid"
    return ["bootx64-" + reason] if reason else []


def _efi(f, size):
    dos = f.read(64)
    if dos[:2] != b"MZ" or len(dos) != 64:
        return "invalid"
    pos, = struct.unpack_from("<I", dos, 60)
    f.seek(pos)
    header = f.read(96)
    if pos < 64 or len(header) != 96 or header[:4] != b"PE\0\0":
        return "invalid"
    machine, sections = struct.unpack_from("<HH", header, 4)
    optional, = struct.unpack_from("<H", header, 20)
    magic, = struct.unpack_from("<H", header, 24)
    subsystem, = struct.unpack_from("<H", header, 92)
    if (not 1 <= sections <= 96 or optional < 96 or magic not in (0x10B, 0x20B)
            or subsystem not in (10, 11, 12) or pos + 24 + optional + sections * 40 > size):
        return "invalid"
    table = pos + 24 + optional
    f.seek(table)
    for length, offset in struct.iter_unpack("<16xII16x", f.read(sections * 40)):
        if length and (offset < table + sections * 40 or offset + length > size):
            return "invalid"
    if machine != 0x8664:
        return "arch"
    return None if magic == 0x20B and optional >= 112 else "invalid"


def _macho(f, size):
    magic = f.read(4)
    fat = {b"\xca\xfe\xba\xbe": ">IIIII", b"\xbe\xba\xfe\xca": "<IIIII",
           b"\xca\xfe\xba\xbf": ">IIQQII", b"\xbf\xba\xfe\xca": "<IIQQII"}
    x64 = 0x01000007
    if magic in fat:
        fmt = fat[magic]
        count, = struct.unpack(fmt[0] + "I", f.read(4))
        end = 8 + count * struct.calcsize(fmt)
        if not 1 <= count <= 64 or end > size:
            return "invalid"
        target = None
        for cpu, _, offset, length, *_ in struct.iter_unpack(fmt, f.read(end - 8)):
            if offset < end or length < 28 or offset + length > size:
                return "invalid"
            if cpu == x64:
                target = offset, length
        if target is None:
            return "arch"
        offset, size = target
        f.seek(offset)
    else:
        f.seek(0)
    base = f.tell()
    mark, cpu, _, kind, commands, length, _ = struct.unpack("<7I", f.read(28))
    if mark not in (0xFEEDFACE, 0xFEEDFACF):
        return "invalid"
    if cpu != x64:
        return "invalid" if magic in fat else "arch"
    if mark != 0xFEEDFACF or kind != 11 or not commands or not commands * 8 <= length <= size - 32:
        return "invalid"

    if length > 256 * 1024:
        raise ValueError
    f.seek(base + 32)
    data = f.read(length)
    pos = 0
    for _ in range(commands):
        cmd, step = struct.unpack_from("<II", data, pos)
        if step < 8 or pos + step > length:
            return "invalid"
        if cmd == 0x19:  # LC_SEGMENT_64, offsets relative to this slice
            offset, count = struct.unpack_from("<QQ", data, pos + 40)
            if step < 72 or offset + count > size:
                return "invalid"
        pos += step
    if pos != length:
        return "invalid"


def _info(f, size):
    if size > 1024 * 1024:
        raise ValueError
    try:
        data = plistlib.loads(f.read(size))
    except Exception:
        return "invalid"
    if not isinstance(data, dict) or not isinstance(data.get("CFBundleIdentifier"), str) or not data["CFBundleIdentifier"]:
        return "invalid"
    return data


def _version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,3}(?:\.[0-9]{1,3}){0,2}", value):
        raise ValueError
    return tuple(map(int, (value.split(".") + ["0", "0"])[:3]))


def inspect_payloads(config: dict, oc: Path, darwin: str, *, locations=None, known=()) -> list[str]:
    issues = set()
    location = "OpenCore.efi"

    def flag(code):
        issues.add(code)
        if locations is not None:
            targets = locations.setdefault(code, [])
            if location not in targets:
                targets.append(location)

    def inspect(label, parts, check):
        try:
            result = _inspect(oc, parts, check)
        except FileNotFoundError:
            result = "missing"
        except (OSError, ValueError):
            flag("payload-unverified")
            return
        except struct.error:
            result = "invalid"
        if isinstance(result, str):
            flag(label + "-" + result)
        else:
            return result

    inspect("opencore", ["OpenCore.efi"], _efi)
    for section, key in (("UEFI", "Drivers"), ("Kernel", "Add")):
        group = config.get(section, {})
        rows = group.get(key, []) if isinstance(group, dict) else None
        if not isinstance(rows, list) or len(rows) > 512:
            issues.add("payload-unverified")
            continue
        for index, row in enumerate(rows):
            location = f"{section}/{key} #{index + 1}"
            try:
                if not isinstance(row, dict) or type(row.get("Enabled")) is not bool:
                    raise ValueError
                if not row["Enabled"]:
                    continue
                if section == "UEFI":
                    inspect("driver", ["Drivers", *_parts(row.get("Path"))], _efi)
                    continue
                if row.get("Arch", "Any") not in ("Any", "x86_64"):
                    continue
                target = _version(darwin)
                if row.get("MinKernel") and target < _version(row["MinKernel"]):
                    continue
                if row.get("MaxKernel") and target > _version(row["MaxKernel"]):
                    continue
                bundle = ["Kexts", *_parts(row.get("BundlePath"))]
                name = bundle[-1].lower().removesuffix(".kext").replace("_", "-")
                if name in known:
                    location += " " + name
                info = inspect("kext-info", bundle + _parts(row.get("PlistPath")), _info)
                exe = row.get("ExecutablePath", "")
                path = [] if exe == "" else _parts(exe)
                if info and info.get("CFBundleExecutable", "") != (path[-1] if path else ""):
                    flag("kext-executable-mismatch")
                if path:
                    inspect("kext-executable", bundle + path, _macho)
            except ValueError:
                flag("payload-unverified")
    return sorted(issues)
