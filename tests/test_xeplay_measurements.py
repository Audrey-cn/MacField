import json
import unittest
from pathlib import Path

from tools.XePlay.Measurements import compare


def recording():
    return {"frames": [{"eligible": True, "presented_ns": n * 20_000_000}
                       for n in range(1, 81)]}


class DisplayMeasurements(unittest.TestCase):
    def test_published_observations(self):
        result = compare.replay()
        self.assertEqual(result["callbacks"], 3157)
        runs = result["runs"].values()
        self.assertEqual(sum(r["zero_presented"] for r in runs), 5)
        self.assertEqual(sum(r["missing_timing"] for r in runs), 0)
        for r in runs:
            self.assertEqual(r["frames"], r["positive_presented"] + r["zero_presented"])
        for key, fps in (("direct", 48.30), ("icb", 47.30)):
            self.assertEqual(result["pooled"][key]["samples"], 1348)
            self.assertAlmostEqual(result["pooled"][key]["fps"], fps, places=2)
        self.assertAlmostEqual(result["pooled"]["change_pct"], -2.07, places=2)
        capture = json.loads(Path(compare.__file__).with_name("observations.json").read_text())
        icb = capture["capture"]["icb"]
        self.assertEqual(icb["compared_pixels"], 9 * 768 * 768)
        self.assertEqual(icb["mismatched_pixels"], 0)

    def test_misses_and_focus(self):
        run = recording()
        frames = run["frames"]
        frames[0]["presented_ns"] = None
        frames[10]["presented_ns"] = 0
        frames[11]["presented_ns"] = None
        frames[40]["eligible"] = False
        pair = compare.compare(recording(), run)["pairs"][0]
        self.assertEqual(pair["direct"]["samples"], 76)
        trial = pair["candidate"]
        self.assertEqual(trial["samples"], 74)
        self.assertEqual(trial["elapsed_ms"], 1520)
        self.assertEqual(trial["over_25ms"], 1)
        self.assertEqual(trial["p99_ms"], 60)
        self.assertEqual(trial["missing_timing"], 2)
        self.assertEqual(trial["zero_presented"], 1)

    def test_invalid_clocks_and_sparse_coverage(self):
        for stamp in (-1, 20_000_000, True, 1.5):
            run = recording()
            run["frames"][1]["presented_ns"] = stamp
            with self.assertRaises(ValueError):
                compare.compare(recording(), run)
        run = recording()
        for frame in run["frames"][1:-1:2]:
            frame["presented_ns"] = None
        run["frames"][2]["presented_ns"] = None
        with self.assertRaisesRegex(ValueError, "coverage"):
            compare.compare(recording(), run)
