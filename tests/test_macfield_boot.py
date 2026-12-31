import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from macfield_boot import STAGES, decide
from macfield_review import review


class BootTests(unittest.TestCase):
    def test_stage_contract(self):
        self.assertEqual(STAGES, ("firmware", "picker", "volume", "kernel", "graphics", "login", "unknown"))
        for stage in STAGES:
            result = decide(stage)
            self.assertEqual(result["stage"], stage)
            self.assertEqual(set(result), {"stage", "evidence", "first", "stop", "rollback", "verify"})
            self.assertTrue(all(result.values()))
            self.assertIn("未核实", result["evidence"][0])
        self.assertIn("读回", decide("picker")["rollback"])
        self.assertIn("实屏", decide("graphics")["verify"])

    def test_real_copy_review(self):
        with tempfile.TemporaryDirectory() as directory:
            oc = Path(directory) / "EFI/OC"
            oc.mkdir(parents=True)
            config = {"Kernel": {"Add": []}, "PlatformInfo": {"Generic": {"MLB": "FILL_ME"}}}
            (oc / "config.plist").write_bytes(plistlib.dumps(config))
            audit = review(None, oc.parent)["efi"]
            result = decide("picker", audit)
            for term in ("占位", "缺少", "示例内核", "暂停"):
                self.assertIn(term, "".join(result["evidence"]))
            self.assertNotIn("FILL_ME", str(result))

    def test_multiple_targets_and_untrusted_text(self):
        audit = {"source": "repository-template", "bootSource": "PRIVATE", "checks": [
            {"issues": [], "review": []},
            {"issues": ["driver-arch", "graphics-conflict", "PRIVATE"], "review": []},
        ]}
        result = decide("graphics", audit)
        self.assertNotIn("PRIVATE", str(result))
        for term in ("模板", "架构", "插件", "未检查"):
            self.assertIn(term, "".join(result["evidence"]))

    def test_invalid_inputs(self):
        for value in (None, [], {}, "PRIVATE", {"checks": [None]}, {"checks": [{"issues": [{}]}]}):
            result = decide(value, value)
            self.assertEqual(result["stage"], "unknown")
            self.assertNotIn("PRIVATE", str(result))


if __name__ == "__main__":
    unittest.main()
