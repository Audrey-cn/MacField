import hashlib
import plistlib
import runpy
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch


beta = runpy.run_path(str(Path(__file__).with_name("package-beta.py")))
scope = beta["package"].__globals__


class BetaPackage(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.source, self.output = root / "build", root / "output"
        self.guide = root / "BETA.md"
        self.guide.write_text("安装与反馈 / Installation and feedback")
        self.contents = self.source / "XeControl.app/Contents"
        for name in beta["FILES"]:
            path = self.contents / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes({
                "Info.plist": plistlib.dumps(beta["IDENTITY"]),
                "AppIcon.icns": b"icns",
                "Assets.car": b"BOMStore",
                "Studio.metallib": b"MTLB",
                "extract.actionsdata": b'{"actions":{"test":{}}}',
                "version.json": b'{"version":1}',
            }.get(path.name, b"fixture"))
        (self.contents / beta["EXECUTABLE"]).chmod(0o755)
        (self.source / "xecontrol").write_bytes(b"CLI")

    def package(self, arch="arm64"):
        return beta["package"](self.source, self.output, arch, self.guide)

    @patch.dict(scope, verify_signature=unittest.mock.Mock())
    @patch("subprocess.check_output")
    def test_archives(self, lipo):
        for arch in ("arm64", "x86_64"):
            lipo.return_value = arch + "\n"
            path, digest = self.package(arch)
            self.assertEqual(path.name, f"XeControl-2.52.1-build139-Beta1-{arch}.zip")
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), digest)
            with zipfile.ZipFile(path) as z:
                self.assertEqual(set(z.namelist()), {"README.md"} | {
                    "XeControl.app/Contents/" + name for name in beta["FILES"]
                })
                self.assertEqual(z.read("README.md"), self.guide.read_bytes())
                binary = z.getinfo("XeControl.app/Contents/MacOS/XeControl")
                self.assertEqual(binary.external_attr >> 16 & 0o777, 0o755)
        self.assertEqual(scope["verify_signature"].call_count, 4)

    def test_unexpected_and_links(self):
        extra = self.contents / "Resources/.private"
        extra.write_text("private")
        with self.assertRaisesRegex(ValueError, "Unexpected"):
            self.package()
        extra.unlink()
        icon = self.contents / "Resources/AppIcon.icns"
        icon.unlink()
        icon.symlink_to(self.guide)
        with self.assertRaisesRegex(ValueError, "Unexpected"):
            self.package()

    def test_missing_and_invalid(self):
        actions = self.contents / "Resources/Metadata.appintents/extract.actionsdata"
        actions.write_text('{"actions":{}}')
        with self.assertRaisesRegex(ValueError, "No App Intents"):
            self.package()
        actions.unlink()
        with self.assertRaisesRegex(ValueError, "Missing files"):
            self.package()

    @patch("subprocess.check_output", return_value="arm64 x86_64")
    def test_reject_universal(self, lipo):
        with self.assertRaisesRegex(ValueError, "Expected arm64"):
            self.package()

    @patch.dict(scope, verify_signature=unittest.mock.Mock(side_effect=[None, ValueError("signature")]))
    @patch("subprocess.check_output", return_value="arm64")
    def test_failed_reverification(self, lipo):
        with self.assertRaisesRegex(ValueError, "signature"):
            self.package()
        self.assertEqual(list(self.output.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
