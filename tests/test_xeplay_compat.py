import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

COMPAT = Path(__file__).resolve().parents[1] / "tools/XePlay/Compatibility"
SITES = (
    '#include "../airconv_thunks.h"',
    "params->ret = [sampler gpuResourceID]._impl;",
    "params->ret = (obj_handle_t)[(CAMetalLayer *)params->handle nextDrawable];",
    "params->ret = (obj_handle_t)MTLCopyAllDevices();",
)


class DirectCompatibility(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.source = self.root / "DXMT source"
        self.unix = self.source / "src/winemetal/unix"
        self.unix.mkdir(parents=True)
        self.original = self.unix / "winemetal_unix.c"
        self.output = self.root / "local.m"

    def prepare(self, text):
        self.original.write_text(text)
        result = subprocess.run(
            [sys.executable, "-B", COMPAT / "prepare.py", self.source, self.output],
            capture_output=True, text=True,
        )
        self.assertEqual(self.original.read_text(), text)
        return result

    def test_direct_edits_preserve_notice_and_default_enumeration(self):
        notice = "/* Sample upstream notice */\n"
        result = self.prepare(notice + "\n".join(SITES))
        self.assertEqual(result.returncode, 0, result.stderr)
        patched = self.output.read_text()
        self.assertTrue(patched.startswith(notice))
        self.assertEqual(patched.count("xeSamplerID(device, sampler)"), 1)
        self.assertIn("xePresentLayer((CAMetalLayer *)params->handle);\n  " + SITES[2], patched)
        self.assertIn('getenv("XE_DXMT_INTEL_ONLY")', patched)
        self.assertIn('containsString:@"Intel(R) TGL"', patched)
        self.assertIn("else {\n    " + SITES[3], patched)
        for token in ("XE_DXMT_ICB", "xePresented", "DXMTFrameTime", "addCompletedHandler"):
            self.assertNotIn(token, patched + (COMPAT / "DXMTSampler.h").read_text())

    def test_changed_or_ambiguous_source_produces_no_output(self):
        for site in SITES:
            for count in (0, 2):
                with self.subTest(site=site, count=count):
                    result = self.prepare("\n".join(SITES).replace(site, site * count))
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Expected exactly one DXMT v0.81 site", result.stderr)
                    self.assertFalse(self.output.exists())

    def test_builder_refuses_existing_destination(self):
        wine = self.root / "Wine source"
        runtime = self.root / "Wine root"
        release = self.root / "DXMT release"
        for file in (wine / "configure", self.unix / "cache.c",
                     runtime / "lib/wine/x86_64-unix/ntdll.so",
                     runtime / "lib/wine/x86_64-unix/win32u.so",
                     release / "x86_64-unix/winemetal.so"):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.touch()
        (wine / "VERSION").write_text("Wine version 11.23\n")
        result = subprocess.run(
            ["bash", COMPAT / "build.sh", wine, runtime, self.source, release, self.root],
            capture_output=True, text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("OUT_DIR must be new", result.stderr)
        self.assertFalse((self.root / "winemac.so").exists())
