"""End-to-end decisions from explicitly scoped snapshots and offline EFI copies."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from macfield import plan


def report(later=True, **values):
    raw = dict(cpu="i5-10310U", gpus=["8086:3ea5"], darwin="24.6.0", osBuild="24G84",
               elapsed=260 if later else 140, sleep=dict(sleep=2,wake=2,darkWake=0),
               usb=dict(usbControllers=2, usbDevices=3, usbHIDInterfaces=1, usbHostPorts=19,
                        usbMaxPortsPerController=15),
               audio=dict(devices="3", defaultInput="ready", defaultOutput="ready", outputTransport="builtIn"),
               radio=dict(network="running", wifi="on", awdl="absent", bluetooth="present"))
    raw.update(values)
    return dict(schema=1, host="Intel x86_64", intel=True, osMajor=15, macField=raw,
                checkedAt="2026-12-31T05:" + ("47" if later else "45") + ":00Z")


def route(data, key):
    return next(item for item in data["routes"] if item["id"] == key)


class Recovery(unittest.TestCase):
    def test_usb_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            with zipfile.ZipFile(p/"earlier.zip","w") as z:
                z.writestr("Report.json",json.dumps(report(False)))
            current = report()
            current["macField"]["usb"].update(usbDevices=4, usbHIDInterfaces=2)
            (p/"current.json").write_text(json.dumps(current))
            data = json.loads(subprocess.check_output([sys.executable,"-B",ROOT/"scripts/macfield.py",
                    "--report",p/"current.json","--before",p/"earlier.zip","--json"]))
            self.assertEqual(data["pair"]["changes"]["usb"]["usbHIDInterfaces"], dict(before=1,after=2))
            usb = route(data,"usb")
            self.assertIn("HID", usb["first"])
            self.assertNotIn("超限",str(usb))
            if (ROOT / "machines/cf-sv9-icl/efi/EFI/OC/config.plist").is_file():
                self.assertIn("默认匹配", str(usb))
            else:
                self.assertTrue(data["templateMissing"])
                self.assertNotIn("默认匹配", str(usb))

    def test_template_scope_and_loaded_versions(self):
        src = report(loaded=["lilu"], versions={"lilu": "1.7.9", "whatevergreen": "1.7.1"})
        result = plan(src, ["drivers", "usb"])
        audit = result["efi"]
        self.assertEqual(audit["source"], "repository-template")
        row, = audit["checks"]
        self.assertEqual(row["versions"]["unverified"],
                         sorted(row["comparison"]["common"] + row["comparison"]["copyOnly"]))
        self.assertEqual(row["versions"]["matched"], [])
        self.assertEqual(row["usbMap"]["basis"], "config")
        self.assertEqual(row["usbMap"]["mode"], "default")
        self.assertIn("usb-map-unverified", row["usbMap"]["review"])
        self.assertIn("本机加载 lilu 1.7.9", route(result, "drivers")["evidence"])
        self.assertNotIn("1.7.1", str(result))
        explicit = plan(src, efi=ROOT / "machines/cf-sv9-icl/efi/EFI")["efi"]
        row, = explicit["checks"]
        self.assertEqual(row["usbMap"]["mode"], "unknown")
        self.assertIn("kext-info-missing", row["review"])
        self.assertIn("opencore-missing", row["review"])

    def test_without_reference_tree(self):
        source = report(loaded=["lilu"], versions={"lilu":"1.7.9", "whatevergreen":"1.7.1"})
        with tempfile.TemporaryDirectory() as directory, patch("macfield_review.ROOT", Path(directory)):
            result = plan(source)
        self.assertIn("repository-template", result["missing"])
        self.assertNotIn("efi", result)
        evidence = route(result, "drivers")["evidence"]
        self.assertIn("本机加载 lilu 1.7.9", evidence)
        self.assertIn("没有可比的 EFI 副本", str(evidence))
        self.assertNotIn("whatevergreen", str(evidence))

    def test_no_conflation(self):
        src = report()
        data = plan(src, ["bluetooth","usb","audio"])
        self.assertIn("普通接口运行", route(data,"wireless")["first"])
        self.assertIn("蓝牙控制器可见", str(route(data,"bluetooth")))
        for item in ("bluetooth","usb","audio","wireless"):
            self.assertTrue(all(route(data,item)[k] for k in ("first","verify","stop","rollback","evidence")))
        self.assertNotIn("wake", [r["id"] for r in data["routes"]])

    def test_recheck(self):
        before = report(False)
        now = report()
        now["macField"]["audio"]["devices"] = "2"
        later = dict(report(elapsed=380), checkedAt="2026-12-31T05:49:00Z")
        for value, state in [("3", "returned"), ("2", "unchanged"), ("4", "changed-again"), (None, "unknown")]:
            later["macField"]["audio"]["devices"] = value
            data = plan(now, before=before, later=later)
            self.assertEqual(data["recheck"]["changes"]["audio"]["devices"]["state"], state)
            self.assertEqual("变化字段已恢复" in route(data, "audio")["first"], state == "returned")
        later["macField"]["cpu"] = "i9-13900"
        for invalid in (before, later):
            data = plan(now, before=before, later=invalid)
            self.assertNotEqual(data["recheck"]["status"], "comparable")
            self.assertEqual(data["recheck"]["changes"], {})

    def test_flicker_is_not_a_wireless_diagnosis(self):
        record = dict(report(), findings=[dict(topic="hold", verdict="attention")])
        data = plan(record, ["flicker"])
        self.assertEqual(data["routes"][0]["id"], "stop")
        flicker = route(data, "flicker")
        self.assertEqual(flicker["status"], "unknown")
        self.assertIn("投屏停测", flicker["stop"])

    def test_panel_geometry_and_rate(self):
        mode = dict(width=1600, height=1000, pixelWidth=3200, pixelHeight=2000, milliHz=60000)
        for edits, hint in [(dict(width=3200, height=2000), "渲染尺寸、刷新率相同"),
                            (dict(pixelWidth=1600, pixelHeight=1000), "桌面尺寸、刷新率相同")]:
            old = report(False, panel=dict(mode, **edits))
            data = plan(report(panel=mode), before=old)
            self.assertIn(hint, str(route(data, "flicker")["evidence"]))
            self.assertEqual(route(data, "flicker")["status"], "unknown")
            old["macField"]["panel"]["milliHz"] = 48000
            self.assertNotIn(hint, str(plan(report(panel=mode), before=old)))
        for value in [True, 0, "PRIVATE", 32768]:
            data = plan(report(panel=dict(mode, width=value)), before=report(False, panel=mode))
            self.assertNotIn("panel", data["observations"])
            self.assertNotIn("panel", data["pair"]["changes"])

    def test_changed_configuration_and_clock(self):
        for earlier, expected in [(report(),"time-order"),(report(False, elapsed=500),"boot-or-clock-changed"),
                (report(False,cpu="i9-13900"),"different-configuration"),
                (report(False,gpus=[]),"incomplete"),(report(False,osBuild="24G85"),"different-configuration"),
                (dict(report(False),intel=False),"not-intel")]:
            pair = plan(report(),before=earlier)["pair"]
            self.assertEqual(pair["status"],expected)
            self.assertEqual(pair["changes"],{})

    def test_wake_needs_physical_confirmation(self):
        for counts,events,state in [((2,3),(10,12),"no-new-sleep"),((3,3),(144,205),"paired"),
                                    ((3,3),(144,135),"incomplete"),((3,2),(144,205),"unconfirmed")]:
            now=report(sleep=dict(sleep=counts[0],wake=counts[1],darkWake=0),
                       kernelEvents=dict(sleep=events[0],wake=events[1]))
            wake=route(plan(now,before=report(False)),"wake")
            self.assertEqual(wake["kernel"],state)
            self.assertEqual(wake["status"]=="observed",state=="paired")
            self.assertIn("黑边",wake["first"])

    def test_only_known_values(self):
        poisoned = report(audio=dict(outputTransport="PRIVATE",defaultOutput="PRIVATE", devices="PRIVATE"),
                          radio=dict(awdl="PRIVATE",bluetooth="PRIVATE"), loaded=["lilu"],
                          versions={"lilu":"PRIVATE","PRIVATE":"9.0"}, usb={"usbDevices":True,"PRIVATE":10})
        out=plan(poisoned,["audio","usb","wireless","bluetooth","drivers"],before=report(False))
        self.assertNotIn("PRIVATE",str(out))
        self.assertNotIn("usb",out.get("observations",{}))
        self.assertNotIn("kernelEvents",out.get("observations",{}))

    def test_version_and_audio(self):
        source=report(loaded=["lilu"],versions={"lilu":"1.7.9"},
                      audio=dict(defaultOutput="ready",outputTransport="hdmi"))
        result=plan(source,before=report(False))
        self.assertIn("1.7.9",str(route(result,"drivers")))
        self.assertIn("显示器",route(result,"audio")["first"])
        empty=report(audio=dict(devices="0",defaultOutput="none"))
        self.assertIn("未枚举",route(plan(empty),"audio")["first"])

    def test_stop_first(self):
        record=dict(report(),findings=[dict(topic="hold",verdict="attention")])
        out=plan(record,["wake"],stage="graphics")
        self.assertEqual([r["id"] for r in out["routes"]][:2],["stop","boot"])
        self.assertEqual(route(out,"boot")["stage"],"graphics")
        self.assertIn("投屏停测",route(out,"wake")["stop"])


if __name__ == "__main__":
    unittest.main()
