import platform
import subprocess
import tempfile
import unittest
from pathlib import Path


CHECKS = Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/Checks"


@unittest.skipUnless(platform.system() == "Darwin", "Metal SDK requires macOS")
class MetalChecks(unittest.TestCase):
    def test_build_and_reject_unknown_options(self):
        with tempfile.TemporaryDirectory() as directory:
            for probe in ("ResourceIDLifetime", "BufferContract", "IndirectDraw"):
                with self.subTest(probe=probe):
                    binary = Path(directory) / probe
                    subprocess.run([
                        "xcrun", "clang++", "-std=c++17", "-fobjc-arc",
                        "-mmacosx-version-min=13.0", str(CHECKS / f"{probe}.mm"),
                        "-framework", "Foundation", "-framework", "Metal",
                        "-framework", "IOKit", "-o", str(binary),
                    ], check=True)
                    result = subprocess.run([binary, "--unknown"], capture_output=True)
                    self.assertEqual(result.returncode, 2)
                    self.assertIn(b"usage:", result.stderr)
