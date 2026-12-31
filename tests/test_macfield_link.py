"""Read real repository templates through the same CLI as a XeControl report."""
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield import plan

Z690 = ROOT / "machines/z690-13900-rpl/efi"
SV9 = ROOT / "machines/cf-sv9-icl/efi"


def report(**fields):
    sample = dict(cpu="i9-13900", gpus=["1002:731f", "8086:a780"], osBuild="25G342",
                  darwin="25.6.0", loaded=["lilu", "whateverxe"])
    sample.update(fields)
    return dict(schema=1, intel=True, host="Intel x86_64", osMajor=26, macField=sample)


class LinkTests(unittest.TestCase):
    def test_archive_to_template(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "user.zip"
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("Report.json", json.dumps(report()))
                archive.writestr("EFI/OC/config.plist", "PRIVATE")
            data = subprocess.check_output([sys.executable, "-B", ROOT / "scripts/macfield.py",
                                            "--report", source, "--json"])
        result = json.loads(data)
        self.assertNotIn(b"PRIVATE", data)
        self.assertEqual(result["hardware"]["id"], "z690-5700xt")
        audit = result["efi"]
        self.assertFalse(audit["bootLoaderChecked"])
        self.assertFalse(audit["payloads"])
        self.assertFalse(plan(efi=SV9 / "EFI/OC")["efi"]["bootLoaderChecked"])
        self.assertEqual((audit["source"], audit["bootSource"]), ("repository-template", "unverified"))
        row, = audit["checks"]
        self.assertEqual(row["comparison"]["common"], ["lilu", "whateverxe"])
        self.assertNotIn("applealc", row["enabled"])
        self.assertFalse(row["locations"])
        self.assertFalse(any(code.endswith("-missing") for code in row["review"]))
        copy = plan(report(), efi=Z690)["efi"]
        self.assertTrue(copy["bootLoaderChecked"])
        self.assertTrue(copy["payloads"])
        self.assertIn("bootx64-missing", copy["checks"][0]["review"])
        self.assertIn("kext-info-missing", copy["checks"][0]["review"])

    def test_same_kernel_only(self):
        selected = plan(report(), efi=SV9)["efi"]
        self.assertEqual(selected["source"], "selected-copy")
        drift = selected["checks"][0]["comparison"]
        self.assertIn("whatevergreen", drift["copyOnly"])
        self.assertIn("whateverxe", drift["runtimeOnly"])
        self.assertIsNone(plan(report(), efi=SV9, darwin="24.6.0")["efi"]["checks"][0]["comparison"])
        for v in ("25", "25.6", "26.0.0", "25.6.0 PRIVATE"):
            with self.assertRaises(ValueError):
                plan(efi=SV9, darwin=v)

    def test_conflicts(self):
        for src in (report(darwin="24.6.0"), report(osBuild="24G84")):
            result = plan(src)
            self.assertTrue(result["kernelConflict"])
            self.assertNotIn("efi", result)
            self.assertIsNone(result["hardware"]["capabilities"])
        conflict = plan(report(loaded=["whatevergreen", "whateverxe"]), ["audio"])
        self.assertEqual([r["id"] for r in conflict["routes"][:2]], ["stop", "graphics"])

    def test_do_not_guess(self):
        for src in (report(cpu="i7-12700K"), report(cpu="i9-14900K"),
                    report(osBuild="25G343"), report(gpus=["8086:a780"]),
                    report(gpus=["1002:743f", "8086:a780"])):
            self.assertNotIn("efi", plan(src))
        for host in ("Apple silicon · arm64", "Apple silicon · Rosetta x86_64"):
            result = plan(dict(report(), intel=False, host=host))
            self.assertNotIn("hardware", result)
            self.assertNotIn("efi", result)
        old = report()
        del old["macField"]
        self.assertNotIn("efi", plan(old))

    def test_no_private_values(self):
        x = plan(report(loaded=["lilu", "PRIVATE"]))
        self.assertIsNone(x["efi"]["checks"][0]["comparison"])
        self.assertNotIn("PRIVATE", str(x))
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "config.plist"
            row = dict(BundlePath="PRIVATE.kext", Enabled=True, PlistPath="Contents/Info.plist")
            dest.write_bytes(plistlib.dumps(dict(Kernel=dict(Add=[row]))))
            result = plan(efi=dest)["efi"]
            self.assertFalse(result["payloads"])
            self.assertEqual([r["darwin"] for r in result["checks"]], ["24.6.0", "25.6.0"])
            directory = plan(efi=dest.parent)["efi"]
            self.assertIn("kext-info-missing", directory["checks"][0]["review"])
            self.assertNotIn("PRIVATE", str(directory))
            self.assertNotIn(tmp, str(directory))

    def test_loader_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            oc = folder / "OC"
            oc.mkdir()
            runtime = dict(Path="OpenRuntime.efi", Enabled=False)
            config = dict(UEFI=dict(Drivers=[runtime]), Kernel=dict(Add=[]))
            (oc / "config.plist").write_bytes(plistlib.dumps(config))
            row = plan(efi=folder)["efi"]["checks"][0]
            self.assertIn("openruntime-disabled", row["issues"])
            self.assertIn("bootx64-missing", row["review"])
            (folder / "BOOT").mkdir()
            (folder / "BOOT/bootx64.efi").write_bytes(b"bad")
            self.assertIn("bootx64-invalid", plan(efi=folder)["efi"]["checks"][0]["issues"])
            self.assertNotIn("bootx64-invalid", plan(efi=oc)["efi"]["checks"][0]["issues"])


if __name__ == "__main__":
    unittest.main()
