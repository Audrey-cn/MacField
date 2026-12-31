import sys
import unittest
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield_matrix import coverage, match, rows


class MatrixTests(unittest.TestCase):
    def test_cases(self):
        for row in rows():
            with self.subTest(case=row["id"]):
                cpu = "Intel(R) Core(TM) " + row["cpu"] + " CPU @ 2.00GHz"
                gpus = [gpu.upper() for gpu in reversed(row["gpus"])]
                result = match(cpu, gpus, row["os_major"], row["build"])
                self.assertEqual(result["confidence"], "exact")
                for key in ("id", "generation", "family", "guide", "evidence", "status"):
                    self.assertEqual(result[key], row[key])
                for key in ("guide", "evidence"):
                    self.assertTrue((ROOT / row[key]).is_file())
                self.assertEqual(result["capabilities"], row["capabilities"])
                self.assertEqual(set(row["capabilities"]), {"boot", "graphics", "media", "power", "wake"})
                for item in row["capabilities"].values():
                    self.assertIn(item["status"], {"verified", "partial", "paused", "unknown"})
                    self.assertTrue(item["summary"])
                    self.assertTrue((ROOT / item["evidence"]).is_file())

    def test_coverage(self):
        self.assertEqual([row["generation"] for row in coverage() if row["status"] == "untested"],
                         [12, 14])
        self.assertEqual({row["id"] for row in rows() if row["status"] == "historical"},
                         {"sv1", "z690-6500xt"})

    def test_system_selection(self):
        current = next(row for row in rows() if row["id"] == "z690-5700xt")
        other = dict(current, id="other", os_major=15, build="24G84")
        later = dict(current, id="later", build="25G343")
        cpu = "13th Gen Intel(R) Core(TM) i9-13900"
        with patch("macfield_matrix.rows", return_value=[other, later, current]):
            for row in (current, other, later):
                result = match(cpu, current["gpus"], row["os_major"], row["build"])
                self.assertEqual(result["id"], row["id"])
                self.assertEqual(result["confidence"], "exact")
            self.assertIsNone(match(cpu, current["gpus"], 26)["id"])
            self.assertEqual(match(cpu, current["gpus"], 26, "24G84")["confidence"], "build_mismatch")
        self.assertEqual(match("12th Gen Intel Core i9-13900", current["gpus"], 26)["confidence"],
                         "conflict")

    def test_unknown_models(self):
        for cpu, generation in (("i7-1065G7", 10), ("i5-12600K", 12),
                                ("i9-14900KS", 14), ("unknown-private", None)):
            result = match(cpu, ["8086:3ea5"], 15, "24G84")
            self.assertEqual(result["generation"], generation)
            self.assertEqual(result["confidence"], "unknown")
            self.assertIsNone(result["id"])
            self.assertIsNone(result["guide"])
            self.assertNotIn(cpu, str(result))
        self.assertEqual(match("i7-1065G7", [], 15)["family"], "Ice Lake")
        self.assertEqual(match("i5-10310U", [], 15)["family"], "Comet Lake-U")

    def test_downgrades(self):
        pair = ["8086:a780", "1002:731f"]
        for gpus, major, build, expected in (
            (pair, 15, "24G84", "os_mismatch"),
            (pair, 26, "", "build_unknown"),
            (pair, 26, "private-build", "build_mismatch"),
            ([], 26, "25G342", "partial"),
            (pair[:1], 26, "25G342", "partial"),
            (pair + ["1002:743f"], 26, "25G342", "conflict"),
            (pair + pair, 26, "25G342", "conflict"),
            (["private-device"], 26, "25G342", "conflict"),
        ):
            with self.subTest(expected=expected):
                result = match("i9-13900", gpus, major, build)
                self.assertEqual(result["confidence"], expected)
                self.assertIsNone(result["guide"])
                self.assertIsNone(result["capabilities"])
                self.assertNotIn("private", str(result))
                if expected in ("partial", "conflict"):
                    self.assertIsNone(result["id"])

    def test_historical_config(self):
        result = match("i9-13900", ["8086:a780", "1002:743f"], 26, "25G342")
        self.assertEqual(result["id"], "z690-6500xt")
        self.assertEqual(result["status"], "historical")


if __name__ == "__main__":
    unittest.main()
