import pathlib
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "requires macOS SDK")
class ReadbackBuild(unittest.TestCase):
    def test_public_metal_build(self):
        source = pathlib.Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/Readback"
        with tempfile.TemporaryDirectory() as directory:
            for arch in ("x86_64", "arm64"):
                with self.subTest(arch=arch):
                    subprocess.run([
                        "xcrun", "clang++", "-std=c++17", "-fobjc-arc", "-Wall", "-Wextra",
                        "-Werror", "-mmacosx-version-min=26.0", "-arch", arch,
                        "Readback.mm", "verify.mm", "-framework", "Foundation",
                        "-framework", "Metal", "-framework", "IOKit",
                        "-o", str(pathlib.Path(directory) / arch),
                    ], cwd=source, check=True)

    def test_export_builds_and_rejects_unknown_modes(self):
        source = pathlib.Path(__file__).resolve().parents[1] / "tools/Metal3Bridge/Readback"
        with tempfile.TemporaryDirectory() as directory:
            for arch in ("x86_64", "arm64"):
                with self.subTest(arch=arch):
                    subprocess.run([
                        "xcrun", "clang++", "-std=c++17", "-fobjc-arc", "-Wall", "-Wextra",
                        "-Werror", "-mmacosx-version-min=14.0", "-arch", arch, "Export.mm",
                        "-framework", "Foundation", "-framework", "Metal", "-framework", "IOKit",
                        "-framework", "CoreImage", "-framework", "CoreGraphics", "-framework", "ImageIO",
                        "-o", str(pathlib.Path(directory) / arch)
                    ], cwd=source, check=True)
            binary = pathlib.Path(directory) / platform.machine()
            output = pathlib.Path(directory) / "images"
            for args in (("invalid", "mono"), ("auto", "invalid")):
                p = subprocess.run([binary, *args, output, "input.png"], capture_output=True)
                self.assertEqual(p.returncode, 2)
                self.assertFalse(output.exists())


class ReadbackMeasurements(unittest.TestCase):
    def test_complete_pairs(self):
        import json
        import runpy
        source = pathlib.Path(__file__).resolve().parents[1] / 'tools/Metal3Bridge/Readback'
        summarize = runpy.run_path(str(source / 'summarize.py'))['summarize']
        runs = json.loads((source / 'measurements.json').read_text())
        self.assertEqual([r['change_pct'] for r in summarize(runs)], [-19.78, 1.29, 1.36])
        for edit in (dict(frame=2), dict(wall_us=float('nan')), dict(mismatches=1),
                     dict(warmup=False), dict(route='reused')):
            bad = [runs[0][:1] + [dict(runs[0][1], **edit)] + runs[0][2:]] + runs[1:]
            with self.assertRaises(ValueError):
                list(summarize(bad))
        with self.assertRaises(ValueError):
            list(summarize(runs[1:]))
