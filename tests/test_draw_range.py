import platform
import subprocess
import tempfile
import unittest
from pathlib import Path


SOURCE = Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/DrawRange"


@unittest.skipUnless(platform.system() == "Darwin", "Metal SDK requires macOS")
class DrawRange(unittest.TestCase):
    def test_build_and_reject_invalid_mode(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "DrawRange"
            subprocess.run([
                "xcrun", "clang++", "-std=c++17", "-fobjc-arc",
                "-mmacosx-version-min=13.0", "Check.mm", "DrawRange.mm",
                "-framework", "Foundation", "-framework", "Metal",
                "-framework", "IOKit", "-o", str(binary),
            ], cwd=SOURCE, check=True)
            result = subprocess.run([binary, "--draw"], capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertIn(b"usage:", result.stderr)
