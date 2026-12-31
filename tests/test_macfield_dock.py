"""Offline dock triage with no display or dock required."""
import json
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]


def cli(*args):
    return subprocess.check_output(
        [sys.executable, "-B", "scripts/macfield.py", "--symptom", "dock", *args],
        cwd=ROOT, text=True,
    )


class Dock(unittest.TestCase):
    def test_without_report(self):
        output = cli()
        result = json.loads(cli("--json"))
        self.assertEqual(result["mode"], "read-only")
        row, = result["routes"]
        self.assertEqual(row["id"], "dock")
        self.assertEqual(row["findings"], [])
        self.assertIn("Dock comparison", (ROOT / row["guide"]).read_text())
        for field in ("first", "verify"):
            self.assertIn(row[field], output)
        for phrase in ("视频路径", "供电来源", "独立或镜像", "实际画面", "不拔插", "不改设置"):
            self.assertIn(phrase, row["first"])
        for phrase in ("单屏", "接坞", "停测", "保留原接线和设置", "匿名"):
            self.assertIn(phrase, row["verify"])

    def test_stop_first_and_deduplicate(self):
        result = json.loads(cli("--symptom", "stop", "--symptom", "dock", "--json"))
        self.assertEqual([row["id"] for row in result["routes"]], ["stop", "dock"])


if __name__ == "__main__":
    unittest.main()
