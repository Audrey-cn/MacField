from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/compare_shader.py"


class ShaderComparison(unittest.TestCase):
    def run_tool(self, *args):
        return subprocess.run([sys.executable, "-B", SCRIPT, *args], capture_output=True, text=True)

    def test_sample(self):
        result = self.run_tool()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.splitlines(), [
            "full_width reference=5920 candidate=5920 same=5536 different=384 first_offset=2569",
            "control reference=5920 candidate=5920 same=5920 different=0 first_offset=none",
        ])

    def test_truncation_and_control(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp) / "a", Path(tmp) / "b"
            a.write_bytes(b"private")
            b.write_bytes(b"pri")
            for left, right in ((a, b), (b, a)):
                result = self.run_tool(left, right, "--control", right)
                self.assertEqual(result.returncode, 0)
                self.assertEqual(result.stdout.splitlines(), [
                    f"original reference={left.stat().st_size} candidate={right.stat().st_size} "
                    "same=3 different=4 first_offset=3",
                    f"control reference={right.stat().st_size} candidate={right.stat().st_size} "
                    f"same={right.stat().st_size} different=0 first_offset=none",
                ])

    def test_invalid_input_is_private(self):
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "private"
            empty.touch()
            for args in [(empty, SCRIPT), (SCRIPT, empty), (SCRIPT, empty.parent),
                         (SCRIPT, SCRIPT, "--control", empty), (empty,), ("--private",)]:
                result = self.run_tool(*args)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")
                self.assertNotIn("private", result.stderr)
                self.assertNotIn(tmp, result.stderr)
