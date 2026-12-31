"""Offline payload fixtures, using minimal Intel EFI and Mach-O headers."""
from pathlib import Path
import plistlib
import runpy
import struct
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
inspect_payloads = runpy.run_path(str(ROOT / "scripts/macfield_payload.py"))["inspect_payloads"]
def efi_header():
    pe = bytearray(64 + 24 + 112 + 40)
    pe[:2] = b"MZ"
    struct.pack_into("<I", pe, 60, 64)
    struct.pack_into("<4sHH", pe, 64, b"PE\0\0", 0x8664, 1)
    struct.pack_into("<HH", pe, 84, 112, 0)
    struct.pack_into("<H", pe, 88, 0x20B)
    struct.pack_into("<H", pe, 156, 10)
    return pe


def fat_header():
    cpu = 0x1000007
    thin = struct.pack("<8I", 0xFEEDFACF, cpu, 3, 11, 1, 72, 0, 0)
    thin += struct.pack("<II64x", 0x19, 72)
    return struct.pack(">7I", 0xCAFEBABE, 1, cpu, 3, 28, len(thin), 0) + thin

class Payload(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.oc = Path(temp.name)
        self.core = self.oc / "OpenCore.efi"
        self.core.write_bytes(efi_header())
        self.entry = dict(Enabled=True, BundlePath="Private.kext", PlistPath="Contents/Info.plist",
                          ExecutablePath="Contents/MacOS/Private")
        self.config = {"Kernel": {"Add": [self.entry]}}
        bundle = self.oc / "Kexts/Private.kext"
        self.exe = bundle / self.entry["ExecutablePath"]
        self.exe.parent.mkdir(parents=True)
        self.info = bundle / self.entry["PlistPath"]
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier="private", CFBundleExecutable="Private")))
        self.fat = fat_header()
        self.exe.write_bytes(self.fat)

    def check(self, *issues):
        self.assertEqual(inspect_payloads(self.config, self.oc, "25.6.0"), sorted(issues))

    def test_fat_and_thin(self):
        self.check()
        cpu, _, offset, length = struct.unpack_from(">4I", self.fat, 8)
        self.assertEqual(cpu, 0x1000007)
        thin = bytearray(self.fat[offset:offset+length])
        self.exe.write_bytes(thin)
        self.check()
        self.exe.write_bytes(thin[:-1])
        self.check("kext-executable-invalid")
        struct.pack_into("<I", thin, 4, 0x100000C)
        self.exe.write_bytes(thin)
        self.check("kext-executable-arch")
        self.exe.write_bytes(self.fat[:offset] + thin + self.fat[offset+length:])
        self.check("kext-executable-invalid")
        for data in (b"", self.fat[:4], self.fat[:offset], thin[:10]):
            self.exe.write_bytes(data)
            self.check("kext-executable-invalid")

    def test_filter_and_deduplicate(self):
        self.exe.unlink()
        self.config["Kernel"]["Add"] *= 2
        self.entry.update(MinKernel="25.6", MaxKernel="25.6.0")
        self.check("kext-executable-missing")
        for update in (dict(MaxKernel="25.5.99"), dict(MaxKernel="", MinKernel="26"),
                       dict(MinKernel="", Arch="i386"), dict(Arch="Any", Enabled=False)):
            self.entry.update(update)
            self.check()

    def test_codeless(self):
        self.entry["ExecutablePath"] = ""
        self.check("kext-executable-mismatch")
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier="private")))
        self.check()
        self.info.write_bytes(b"not a plist")
        self.check("kext-info-invalid")
        self.info.write_bytes(b"x" * (1024**2 + 1))
        self.check("payload-unverified")

    def test_efi(self):
        self.config["UEFI"] = {"Drivers": [dict(Enabled=True, Path="Private.efi")]}
        self.check("driver-missing")
        path = self.oc / "Drivers/Private.efi"
        path.parent.mkdir()
        pe = efi_header()
        struct.pack_into("<H", pe, struct.unpack_from("<I", pe, 60)[0] + 4, 0xAA64)
        path.write_bytes(pe)
        self.check("driver-arch")
        path.write_bytes(pe[:-1])
        self.check("driver-invalid")
        self.core.unlink()
        path.write_bytes(b"MZ")
        self.check("opencore-missing", "driver-invalid")

    def test_unsafe(self):
        self.exe.unlink()
        self.exe.symlink_to(self.core)
        self.check("payload-unverified")
        self.exe.unlink()
        self.exe.parent.rmdir()
        self.exe.parent.symlink_to(self.oc)
        self.check("payload-unverified")
        for value in ("../Private", "/Private", "..\\Private", "Private\0"):
            self.entry["BundlePath"] = value
            self.check("payload-unverified")


if __name__ == "__main__":
    unittest.main()
