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
        for field in ("first", "verify"):
            self.assertIn(row[field], output)
        for phrase in ("各品牌", "单屏", "多屏", "直连", "接坞", "视频路径", "供电来源",
                       "独立或镜像", "HiDPI", "亮度", "实际画面", "不拔插", "不改设置"):
            self.assertIn(phrase, row["first"])
        for phrase in ("一块屏的一条记录即可", "黑屏", "闪烁", "外设失联", "GPU 重置",
                       "立即停测", "保留原接线和设置", "匿名"):
            self.assertIn(phrase, row["verify"])

    def test_bilingual_single_screen_template(self):
        row, = json.loads(cli("--json"))["routes"]
        guide = (ROOT / row["guide"]).read_text().split("## 逐屏反馈 / Display reports")[1]
        guide = guide.split('<a id="dual">')[0]
        for phrase in ("各品牌", "直连", "接坞", "单屏填一行即可", "多屏", "缺项写未知",
                       "All brands", "directly connected", "docked", "One row is enough",
                       "multiple screens", "Mark gaps unknown", "Stop testing"):
            self.assertIn(phrase, guide)
        for label, fields in (
            ("中文", "机型 · macOS 版本 · 显卡 | 屏幕位置 | 视频路径 | 供电 | 单屏／独立／镜像 | 系统识别 | HiDPI | 亮度 | 实际画面"),
            ("English", "Model · macOS version · GPU | Screen position | Video path | Power | Single / extended / mirrored | Detected | HiDPI | Brightness | Visible result"),
        ):
            self.assertIn(f"- {label} `{fields}`", guide.splitlines())

    def test_stop_first_and_deduplicate(self):
        result = json.loads(cli("--symptom", "stop", "--symptom", "dock", "--json"))
        self.assertEqual([row["id"] for row in result["routes"]], ["stop", "dock"])


if __name__ == "__main__":
    unittest.main()
