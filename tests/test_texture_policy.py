import contextlib
import io
from pathlib import Path
import runpy
import unittest

check = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/check.py"))
texture_policy = check["texture_policy"]


class TexturePolicyTest(unittest.TestCase):
    def setUp(self):
        digests = {r["pattern"]: r["pixel_sha256"] for r in check["rows"]("textures")}
        self.records = []
        for run in range(1, 13):
            system = run % 4 in (2, 3)
            for pattern, digest in digests.items():
                rates = {"default": 40 if system else 20}
                if system:
                    rates["adaptive"] = 50 if pattern == "gradient" and run != 2 else 40
                for route, rate in rates.items():
                    self.records.append(dict(
                        run=str(run), policy="system" if system else "off",
                        route=route, pattern=pattern, pixel_sha256=digest,
                        gpu_ms=f"{2 * 4096**2 * 4 * 16 / rate / 1e6:.3f}",
                        effective_gbs=f"{rate:.4f}"))

    def test_medians_and_paired_wins(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            texture_policy(reversed(self.records))
        gradient, noise = output.getvalue().splitlines()
        self.assertIn("off/default 20.0000", gradient)
        self.assertIn("system/default 40.0000 (+100.0% vs off)", gradient)
        self.assertIn("system/adaptive 50.0000 (+150.0% vs off, +25.0% vs system/default)", gradient)
        self.assertIn("wins 5/6", gradient)
        self.assertIn("wins 0/6", noise)

    def test_invalid_samples(self):
        for change in (dict(run="13"), dict(policy="system"), dict(route="adaptive"),
                       dict(pattern="noise"), dict(pixel_sha256="0" * 64),
                       dict(gpu_ms="nan"), dict(gpu_ms="1.000"),
                       dict(effective_gbs="inf"), dict(effective_gbs="0.0000"),
                       dict(effective_gbs="20.00000")):
            with self.subTest(change=change), self.assertRaises(ValueError):
                texture_policy([dict(self.records[0], **change)] + self.records[1:])
        for records in (self.records[:-1], self.records[:-1] + self.records[:1]):
            with self.assertRaises(ValueError):
                texture_policy(records)


if __name__ == "__main__":
    unittest.main()
