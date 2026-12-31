import plistlib
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield_efi import analyze


def kext(name, **options):
    return {"Enabled": True, "BundlePath": name + ".kext", **options}


def check(*entries, target="25.0.0"):
    return analyze({"Kernel": {"Add": list(entries)}, "PlatformInfo": {"Automatic": False}}, target)


class OpenCoreTests(unittest.TestCase):
    def test_inclusive_bounds_and_arch(self):
        result = check(kext("Lilu"), kext("WhateverXe", MinKernel="25", MaxKernel="25.0.0"),
                       kext("WhateverGreen", MaxKernel="24.99.99"),
                       kext("AppleALC", Arch="i386"), kext("NVMeFix", Enabled=False))
        self.assertEqual(result["enabled"], ["lilu", "whateverxe"])
        self.assertEqual(result["excluded"], ["applealc", "whatevergreen"])
        self.assertEqual(result["issues"], [])

    def test_conflicts_and_order(self):
        result = check(*(kext(name) for name in ("WhateverXe", "Lilu", "WhateverGreen",
                        "VirtualSMC", "FakeSMC", "itlwm", "AirportItlwm", "LILU")))
        self.assertEqual(result["issues"], ["duplicate-kext", "graphics-conflict", "lilu-order",
                                            "smc-conflict", "wifi-conflict"])
        self.assertEqual(check(kext("Lilu", MinKernel="26"), kext("AppleALC"))["issues"], ["missing-lilu"])

    def test_disjoint_versions(self):
        result = check(kext("Lilu", MaxKernel="24.99.99"), kext("Lilu", MinKernel="25"))
        self.assertEqual(result["issues"], [])
        self.assertEqual(result["excluded"], [])

    def test_invalid_and_private_input(self):
        result = check(kext("private-name"), kext("private-name"), kext("AppleALC", Arch="private"),
                       kext("Lilu", MinKernel="25.0.invalid"), kext("NVMeFix", Enabled="true"))
        self.assertEqual(result["issues"], ["duplicate-kext", "invalid-kext-arch",
                                            "invalid-kext-entry", "invalid-kext-range"])
        self.assertNotIn("private", str(result))
        self.assertEqual(check(kext("AppleALC"), target="invalid")["review"], ["invalid-darwin"])

    def test_repository_templates(self):
        paths = list((ROOT / "machines").glob("*/efi/**/config.plist"))
        self.assertGreaterEqual(len(paths), 3)
        for path in paths:
            config = plistlib.loads(path.read_bytes())
            for target in ("24.6.0", "25.0.0"):
                with self.subTest(template=path.parent.name, target=target):
                    result = analyze(config, target)
                    self.assertEqual(result["issues"], [])
                    self.assertIn("template-identity", result["review"])
                    if "z690-13900-rpl" in path.parts:
                        self.assertEqual("applealc" in result["enabled"], target == "24.6.0")


if __name__ == "__main__":
    unittest.main()
