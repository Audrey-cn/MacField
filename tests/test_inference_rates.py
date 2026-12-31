import subprocess
import sys
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/inference_rates.py"


class InferenceRates(unittest.TestCase):
    def cli(self, *args):
        return subprocess.run([sys.executable, "-B", SCRIPT, *args],
                              capture_output=True, text=True)

    def test_bundled_timings(self):
        result = self.cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertIn("sample cpu | prefill 14 / 103.2ms = 135.659 token/s", lines[0])
        self.assertIn("decode 127 / 1763.75ms = 72.0057 eval/s", lines[0])
        self.assertIn("sample metal | prefill 14 / 246.83ms = 56.7192 token/s", lines[1])
        self.assertIn("decode 127 / 4208.57ms = 30.1765 eval/s", lines[1])
        self.assertNotIn("sha256", result.stdout)

    def test_units_and_distinct_counts(self):
        for args in [("12", "500", "7", "2000"), ("--seconds", "12", ".5", "7", "2")]:
            result = self.cli(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("= 24 token/s | decode 7", result.stdout)
            self.assertIn("= 3.5 eval/s", result.stdout)

    def test_invalid_numbers_and_arity(self):
        for args in [("1", "2", "3"), ("1.5", "2", "3", "4"),
                     ("1", "2", "0", "4"), ("1", "-2", "3", "4"),
                     ("1", "2", "3", "nan"), ("1", "inf", "3", "4"),
                     ("1", "2", "3", "0"), ("1", "1e-320", "3", "4")]:
            with self.subTest(args=args):
                result = self.cli(*args)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")
                self.assertNotIn("Traceback", result.stderr)
