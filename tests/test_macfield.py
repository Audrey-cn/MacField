"""Repository routing, prior XeControl reports and source coverage. No device I/O."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/macfield.py"
sys.path.insert(0, str(SCRIPT.parent))
mf = runpy.run_path(str(SCRIPT))
plan = mf["plan"]


def intel(*rows):
    return {"schema": 1, "intel": True, "host": "Intel x86_64",
            "findings": [dict(topic=topic, verdict=v, detail="PRIVATE") for topic, v in rows]}


class Routing(unittest.TestCase):
    def test_guide_paths(self):
        for key in mf["ROUTES"]:
            guide = plan(symptoms=[key])["routes"][0]["guide"]
            self.assertTrue((ROOT / guide).is_file(), guide)

    def test_prior_report_and_priority(self):
        report = intel(("memory","unknown"), ("metal","good"), ("budget","issue"),
                       ("hold","attention"), ("new-topic","issue"))
        routed = plan(report, ["wake"])
        self.assertEqual([r["id"] for r in routed["routes"]], ["stop","wake","memory"])
        self.assertEqual(routed["os"],"unknown")
        self.assertEqual(routed["missing"],["unmapped-topic"])
        self.assertNotIn("PRIVATE",str(routed))
        self.assertEqual(plan(dict(report, osMajor=26))["os"],"Tahoe")
        self.assertEqual(plan(dict(report, osMajor=15))["os"],"Sequoia")

    def test_unknown_wifi_is_not_a_storage_or_audio_problem(self):
        rows = plan(intel(("wireless","unknown"), ("audio","good"), ("storage","good")))["routes"]
        self.assertEqual([r["id"] for r in rows], ["wireless"])
        self.assertEqual(rows[0]["findings"], [{"topic":"wireless","verdict":"unknown"}])
        self.assertNotIn("PRIVATE",str(rows))

    def test_comparison_does_not_diagnose_intel(self):
        for label in ["Apple silicon · arm64","Apple silicon · Rosetta x86_64"]:
            report = dict(intel(("hold","issue")), intel=False, host=label)
            self.assertEqual(plan(report)["routes"][0]["id"], "baseline")
            self.assertEqual(plan(report, ["boot"])["scope"], "comparison-only")
        for wrong in (dict(intel(),intel=False),dict(intel(),schema=True),dict(intel(),schema=2)):
            with self.assertRaises(ValueError):
                plan(wrong)

    def test_cli_zip_and_invalid_reports(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "input.zip"
            def read(ok):
                out = subprocess.run([sys.executable,"-B",str(SCRIPT),"--report",str(path),"--json"],
                                     text=True,capture_output=True)
                self.assertEqual(out.returncode, 0 if ok else 2, out.stderr)
                self.assertNotIn("PRIVATE", out.stdout + out.stderr)
                return out.stdout
            with ZipFile(path,"w") as z:
                z.writestr("Report.json",json.dumps(intel(("driver","issue"))))
                z.writestr("Assistant.md","PRIVATE")
                z.writestr("nested/escape","PRIVATE")
            self.assertEqual(json.loads(read(True))["routes"][0]["id"],"graphics")
            self.assertFalse((path.parent/"nested").exists())
            with ZipFile(path,"w") as z:
                z.writestr("Report.json", b"x" * (mf["LIMIT"]+1))
            read(False)
            for payload in [b'{"intel":true,"intel":false}', b'null', b'PRIVATE', b'\x00']:
                path.write_bytes(payload)
                read(False)


if __name__ == "__main__":
    unittest.main()
