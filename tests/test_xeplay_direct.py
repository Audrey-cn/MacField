import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

DIRECT = Path(__file__).resolve().parents[1] / "tools/XePlay/Direct"
UNIX = "x86_64-unix"
WINDOWS = "x86_64-windows"


@unittest.skipUnless(os.uname().sysname == "Darwin", "macOS renamex_np")
class DirectTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        environment = patch.dict(os.environ, HOME=str(self.home), DXMT_ICB="chain")
        environment.start()
        self.addCleanup(environment.stop)
        self.base = self.home / "Library/Application Support/XePlay Direct"
        self.old = self.base.with_name("XePlay")
        self.old.mkdir(parents=True)
        self.save = self.old / "save"
        self.save.write_text("original")
        self.game = self.home / "private name.EXE"
        self.game.touch()
        self.wine = self.home / "Wine Devel.app/Contents/Resources/wine"
        self.lib = self.wine / "lib/wine"
        self.release = self.home / "v0.81"
        self.build = self.home / "build"
        self.install = ["--install", *map(str, (self.wine, self.release, self.build))]
        for folder in (self.wine / "bin", self.lib / UNIX, self.lib / WINDOWS,
                       self.release / UNIX, self.release / WINDOWS, self.build):
            folder.mkdir(parents=True)
        for name in ("winemac.so", "winemetal.so"):
            (self.build / name).write_text("built")
        (self.release / UNIX / "winemetal.so").write_text("compiler")
        for name in ("dxgi.dll", "d3d11.dll", "winemetal.dll"):
            (self.release / WINDOWS / name).write_text(name)
        (self.lib / UNIX / "winemac.so").symlink_to(self.save)
        (self.wine / "bin/wine").symlink_to("wine64")
        for name, body in (
            ("wine64", """test "$PWD" = "$(dirname "$1")" || exit 2
test "$HOME" = "${WINEPREFIX%/*}/home" || exit 3
test "$XE_DXMT_INTEL_ONLY:$XE_DXMT_DAILY:$DXMT_ICB" = 1:1: || exit 4
echo "$1"
test ! -e fail || exit 17
"""),
            ("wineserver", 'test "$1" = -w && touch "$WINEPREFIX/waited"'),
        ):
            binary = self.wine / "bin" / name
            binary.write_text("#!/bin/sh\n" + body + "\n")
            binary.chmod(0o755)

    def invoke(self, args, supported=True, reply="", reports=(set(), set())):
        script = DIRECT / "xeplay" if args[0] == "--install" else self.base / "xeplay"
        main = runpy.run_path(str(script))["main"]
        sample = iter(reports)
        with patch.dict(main.__globals__, supported=lambda: supported, graphics_access=lambda: False,
                        report_ids=lambda: next(sample)), patch("sys.stdin", io.StringIO(reply)):
            with contextlib.redirect_stdout(io.StringIO()):
                return main(args)

    def test_install_launch_rollback(self):
        self.assertEqual(self.invoke(self.install), 0)
        lib = self.base / "wine/lib/wine"
        self.assertEqual((lib / UNIX / "dxmt-airconv.so").read_text(), "compiler")
        self.assertFalse((lib / UNIX / "winemac.so").is_symlink())
        self.assertEqual((lib / UNIX / "winemac.so").read_text(), "built")
        self.assertTrue((self.lib / UNIX / "winemac.so").is_symlink())
        self.assertEqual(self.save.read_text(), "original")
        with self.assertRaises(ValueError):
            self.invoke(self.install)
        self.assertEqual(subprocess.check_output([self.base / "xeplay", "status"]), b"direct\n")
        self.assertEqual(self.invoke(["mode", "off"]), 0)
        run = ["run", str(self.game)]
        self.assertEqual(self.invoke(run), 69)
        self.assertEqual(self.invoke(["mode", "direct"]), 0)
        self.assertEqual(self.invoke(["run", "relative.exe"]), 64)
        self.assertEqual(self.invoke(["mode", "icb"]), 64)
        (self.base / ".running").mkdir()
        self.assertEqual(self.invoke(["rollback"], reply="ROLLBACK"), 75)
        (self.base / ".running").rmdir()
        self.assertEqual(self.invoke(run, reports=({1}, {2})), 0)
        self.assertTrue((self.base / "prefix/waited").exists())
        (self.home / "fail").touch()
        self.assertEqual(self.invoke(run, reports=(None, set())), 17)
        self.assertEqual(self.invoke(run, supported=False), 78)
        sessions = {}
        for path in (self.base / "Logs").glob("*/session.json"):
            self.assertEqual(path.stat().st_mode & 0o077, 0)
            self.assertNotIn(str(self.home), path.read_text())
            session = json.loads(path.read_text())
            if session["stage"] != "platform":
                self.assertIs(session.pop("graphicsAccess"), False)
            self.assertEqual(set(session), {"schema", "mode", "action", "stage", "startedAt",
                                            "endedAt", "exitCode", "gpuRestartDelta"})
            self.assertLessEqual(session["startedAt"], session["endedAt"])
            sessions[session["stage"]] = (session["exitCode"], session["gpuRestartDelta"])
        self.assertEqual(sessions, {"complete": (0, 1), "wine": (17, None), "platform": (78, 0)})
        self.invoke(["rollback"], reply="CANCEL")
        self.assertTrue(self.base.exists())
        self.invoke(["rollback"], reply="ROLLBACK")
        self.assertFalse(self.base.exists())
        saved, = self.base.with_name("XePlay Direct-Backups").glob("*/XePlay Direct")
        self.assertFalse((saved / ".running").exists())
        saved.rename(self.base)
        self.assertTrue((self.base / "prefix/waited").exists())
        self.assertEqual(self.save.read_text(), "original")

    def test_bad_paths(self):
        with self.assertRaises(ValueError):
            self.invoke([*self.install[:-1], "relative"])
        (self.build / "winemetal.so").unlink()
        (self.build / "winemetal.so").symlink_to(self.save)
        with self.assertRaises(ValueError):
            self.invoke(self.install)
        self.assertFalse(self.base.exists())
        self.base.symlink_to(self.old)
        with self.assertRaises(ValueError):
            self.invoke(self.install)
        self.assertEqual(self.save.read_text(), "original")


if __name__ == "__main__":
    unittest.main()
