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
    def test_panel_hint(self):
        apple = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
        flag = "-sv1-no-edp"
        config = {"Kernel": {"Add": []}, "PlatformInfo": {"Automatic": False}}
        variables = {"boot-args": "private-value\t" + flag + " debug=1 " + flag}
        config["NVRAM"] = {"Add": {apple: variables}}
        result = analyze(config, "25")
        self.assertNotIn("CF-FV1", result["panelHint"])
        self.assertIn("目标机仍有内屏", result["panelHint"])
        self.assertIn("无内屏改装机", result["panelHint"])
        self.assertEqual(result["issues"], [])
        self.assertEqual(result["review"], [])
        for value in (flag, "private-value", "debug=1"):
            self.assertNotIn(value, str(result))

        generic = "-wex-no-edp"
        variables["boot-args"] = generic
        common = analyze(config, "25")
        self.assertIn("不存在或已断开", common["panelHint"])
        self.assertNotIn("SV1", common["panelHint"])
        variables["boot-args"] = f"{generic} private-value {flag}"
        both = analyze(config, "25")
        for hint in (result, common, both):
            self.assertEqual(hint["panelHint"].count("固件、OpenCore 和桌面"), 1)
            self.assertIn("背光", hint["panelHint"])
        self.assertIn("无内屏改装机", both["panelHint"])
        self.assertIn("不存在或已断开", both["panelHint"])
        for value in (generic, flag, "private-value"):
            self.assertNotIn(value, str(both))

        for args in (flag + "-extra", "x" + flag, flag + "=1", flag.encode(), [flag], None,
                     generic + "-extra", "x" + generic, generic + "=1"):
            with self.subTest(args=args):
                variables["boot-args"] = args
                self.assertNotIn("panelHint", analyze(config, "25"))
        for nvram in ({"Add": {"other": {"boot-args": flag}}},
                      {"Add": {apple: {"other": flag}}},
                      {"Delete": {apple: {"boot-args": flag}}},
                      {"Add": {apple: None}}, {"Add": []}, None):
            with self.subTest(nvram=nvram):
                config["NVRAM"] = nvram
                self.assertNotIn("panelHint", analyze(config, "25"))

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
                    if "v1.0-template" in path.parts and "cf-sv1-tgl" in path.parts:
                        self.assertIn("panelHint", result)
                    if "cf-sv9-icl" in path.parts or "z690-13900-rpl" in path.parts:
                        self.assertNotIn("panelHint", result)
                    if "z690-13900-rpl" in path.parts:
                        self.assertEqual("applealc" in result["enabled"], target == "24.6.0")


if __name__ == "__main__":
    unittest.main()
