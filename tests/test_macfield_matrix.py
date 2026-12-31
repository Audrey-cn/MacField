import json
import subprocess
import sys
import tempfile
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
                self.assertNotIn("sampleRequest", result)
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
        for cpu, generation in (("i7-1065G7", 10), ("i7-1165G7", 11), ("i5-12600K", 12),
                                ("i5-13600K", 13),
                                ("i9-14900KS", 14), ("unknown-private", None)):
            result = match(cpu, ["8086:3ea5"], 15, "24G84")
            self.assertEqual(result["generation"], generation)
            self.assertEqual(result["confidence"], "unknown")
            self.assertIsNone(result["id"])
            self.assertIsNone(result["guide"])
            self.assertNotIn(cpu, str(result))
            if generation is not None:
                request = result["sampleRequest"]
                self.assertEqual(request["reason"], "generation-untested" if generation in (12, 14) else "cpu-untested")
                self.assertEqual(request["guidance"], "CONTRIBUTING.md")
                self.assertTrue((ROOT / request["guidance"]).is_file())
                self.assertTrue(request["existingObservationsOnly"])
                self.assertTrue(request["redactedExcerptOnly"])
                self.assertIsNone(result["capabilities"])
            else:
                self.assertNotIn("sampleRequest", result)
        self.assertEqual(match("i7-1065G7", [], 15)["family"], "Ice Lake")
        self.assertEqual(match("i5-10310U", [], 15)["family"], "Comet Lake-U")

    def test_request_tracks_generation_coverage(self):
        cases = rows()
        sample = dict(cases[0], generation=12, cpu="i7-12700K")
        with patch("macfield_matrix.rows", return_value=cases + [sample]):
            self.assertEqual(match("i5-12600K", [], 26)["sampleRequest"]["reason"], "cpu-untested")
            self.assertNotIn("sampleRequest", match("i7-12700K", [], 26))
        with patch("macfield_matrix.rows", return_value=[]):
            self.assertIn("sampleRequest", match("i9-13900", [], 26))
        for cpu in ("14th Gen Intel Core i5-12600K", "Intel Core i9", "i9-15900K"):
            self.assertNotIn("sampleRequest", match(cpu, [], 26))

    def test_cli_known_generation_new_cpu(self):
        report = dict(schema=1, intel=True, host="Intel x86_64", osMajor=26, findings=[],
                      macField=dict(cpu="i5-13600K", gpus=["8086:a780"], osBuild="25G342", darwin="25.6.0"))
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "Report.json"
            path.write_text(json.dumps(report), encoding="utf-8")
            summary = subprocess.check_output([sys.executable, "-B", str(ROOT / "scripts/macfield.py"),
                                               "--report", str(path)], text=True)
            self.assertIn("该 CPU 尚缺样本", summary)
            self.assertNotIn("本代尚缺样本", summary)
            self.assertNotIn("13600K", summary)

    def test_cli_sample_request(self):
        report = dict(schema=1, intel=True, host="Intel x86_64", osMajor=26, findings=[])
        report["macField"] = dict(cpu="14th Gen Intel(R) Core(TM) i9-14900KS",
                                  gpus=["8086:a780", "1002:731f"], osBuild="25G342")
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "Report.json"
            for kernel in ("25.6.0", "24.6.0"):
                report["macField"]["darwin"] = kernel
                path.write_text(json.dumps(report), encoding="utf-8")
                output = subprocess.check_output([sys.executable, "-B", str(ROOT / "scripts/macfield.py"),
                                                  "--report", str(path), "--json"], text=True)
                result = json.loads(output)
                self.assertNotIn("efi", result)
                summary = subprocess.check_output([sys.executable, "-B", str(ROOT / "scripts/macfield.py"),
                                                   "--report", str(path)], text=True)
                self.assertEqual("本代尚缺样本" in summary, kernel == "25.6.0")
                self.assertNotIn("14900KS", summary)
                hardware = result["hardware"]
                if kernel == "25.6.0":
                    self.assertEqual(hardware["confidence"], "unknown")
                    self.assertIn("sampleRequest", hardware)
                else:
                    self.assertEqual(hardware["confidence"], "conflict")
                    self.assertNotIn("sampleRequest", hardware)
                for value in ("14900KS", "8086:a780", "25G342", "https://"):
                    self.assertNotIn(value, output)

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
