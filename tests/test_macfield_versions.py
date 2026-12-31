"""Offline kext metadata comparison, including both maintained EFI trees."""
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield_versions import compare_versions, valid_version


class Versions(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.oc = Path(temp.name)
        self.entry = dict(Enabled=True, BundlePath="Lilu.kext", PlistPath="Contents/Info.plist")
        self.rows = [self.entry]
        self.info = self.oc / "Kexts/Lilu.kext/Contents/Info.plist"
        self.info.parent.mkdir(parents=True)
        self.write()

    def write(self, version="1.7", identifier="as.vit9696.Lilu"):
        self.info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleVersion=version,
                                                 CFBundleShortVersionString="PRIVATE"), fmt=plistlib.FMT_BINARY))

    def compare(self, **versions):
        return compare_versions({"Kernel": {"Add": self.rows}}, self.oc, "25.6.0", versions)

    def test_selection(self):
        self.entry.update(Arch="x86_64", MinKernel="25.6", MaxKernel="25.6.0")
        self.rows.extend([dict(self.entry, **change) for change in (
            dict(Arch="i386"), dict(Enabled=False), dict(MinKernel="25.6.1"),
            dict(MaxKernel="25.5.9"), dict(MinKernel=False), dict(BundlePath="PRIVATE.kext"))])
        self.assertEqual(self.compare(lilu="1.7.0", PRIVATE="1"), dict(matched=["lilu"], different=[], unverified=[]))
        self.rows.append(self.entry)
        self.assertEqual(self.compare(lilu="1.7"), dict(matched=[], different=[], unverified=["lilu"]))

    def test_versions(self):
        self.write("1.7.0fc1", "AS.vit9696.LILU")
        self.assertEqual(self.compare(lilu="1.7.0fc1")["matched"], ["lilu"])
        self.assertEqual(self.compare(lilu="1.7.0")["different"],
                         [dict(name="lilu", copy="1.7.0fc1", runtime="1.7.0")])
        self.assertEqual(self.compare()["unverified"], ["lilu"])
        for bad in ["1.2.3 PRIVATE", "1.7\n", "١", "1.0.0.0", "1b9999", 1, False, []]:
            self.assertFalse(valid_version(bad))
            self.write()
            self.assertEqual(self.compare(lilu=bad), dict(matched=[], different=[], unverified=["lilu"]))
            self.write(bad)
            self.assertEqual(self.compare(lilu="1.7"), dict(matched=[], different=[], unverified=["lilu"]))

    def test_unreadable_or_missing_metadata(self):
        self.info.unlink()
        for data in (None, b"PRIVATE", b" " * (1024 * 1024 + 1),
                     plistlib.dumps(dict(CFBundleIdentifier="as.vit9696.Lilu", CFBundleShortVersionString="1.7"))):
            if data is not None:
                self.info.write_bytes(data)
            self.assertEqual(self.compare(lilu="1.7"), dict(matched=[], different=[], unverified=["lilu"]))

    def test_wrong_id_and_unsafe_paths(self):
        for identifier in ("PRIVATE.Lilu", "as.vit9696.AppleALC"):
            self.write(identifier=identifier)
            self.assertEqual(self.compare(lilu="1.7")["unverified"], ["lilu"])
        self.write()
        other = self.oc / "PRIVATE"
        self.info.rename(other)
        self.info.symlink_to(other)
        self.assertEqual(self.compare(lilu="1.7")["unverified"], ["lilu"])
        self.entry["PlistPath"] = "../../PRIVATE"
        self.assertEqual(self.compare(lilu="1.7")["unverified"], ["lilu"])
        self.oc = None
        self.assertEqual(self.compare(lilu="1.7")["unverified"], ["lilu"])


if __name__ == "__main__":
    unittest.main()
