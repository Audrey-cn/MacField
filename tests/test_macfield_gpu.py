"""Offline format checks using synthetic report fragments."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/macfield_gpu.py"
summarize = runpy.run_path(str(SCRIPT))["summarize"]
HEADER = "25G342\nIntel UHD Graphics 770\nApplication: private-user\n"
COPY = """BCS Ring is: - busy <-- Appears hung
GFXREG_RING_BUFFER_BCS_RING_HEAD: 0x200040
GFXREG_RING_BUFFER_BCS_RING_TAIL: 0x80
GFXREG_RING_BUFFER_BCS_RING_CTL: 0x0
GFXREG_BLTDEBUG_BCS_IPEHR: 0x0e009002
"""


def wait_report(first=(0x7a000004, 0x104598), second=(0x7a000004, 0x104598)):
    def completion(value, write):
        return [0x7a000204, 0x50107021, 4096, 0, 0, 0,
                *write, 8192 + 64, 0, value, 0, 0x03800000]

    marker = [0x7a000004, 0x4000, 12288 + 64, 0, 3, 24,
              0x0e009002, 3, 8192 + 24 * 64, 0, 0x03800000]
    words = completion(5, first) + marker + completion(6, second)
    lines = [HEADER, "RCS Ring is: - idle"]
    lines.extend(f"{n}: {sent:#x} {returned:#x}" for n in range(64)
                 for sent, returned in [{1: (7, 6), 24: (4, 3)}.get(n, (0, 0))])
    lines.extend(["Dumping RCS ring buffer contents:", "Start Offset: 0x0",
                  f"End Offset: {len(words)*4:#x}"])
    lines.extend(f"0x{i*4:08x} : 0x{value:08x}" for i, value in enumerate(words))
    lines.append("AubList -d " + " ".join(hex(value) for value in words))
    return "\n".join(lines)


class GPUReports(unittest.TestCase):
    def test_stop_and_idle(self):
        row = summarize(HEADER + "RCS Ring is: - idle\n" + COPY)
        self.assertEqual((row["render"], row["copy"], row["copyHeader"], row["copyHeadTail"]),
                         ("idle", "stopped", "semaphore-wait", "different"))
        idle = COPY.replace("- busy <-- Appears hung", "- idle").replace("0x80", "0x40")
        idle = idle.replace("0x0e009002", "0x03800000")
        row = summarize(HEADER + "RCS Ring is: Appears hung\nGFXREG_RENDERDEBUG_IPEHR: 0x61040001\n" + idle)
        self.assertEqual((row["render"], row["renderHeader"], row["copy"], row["copyHeader"]),
                         ("stopped", "csr-base", "idle", "report-head"))
        self.assertEqual(row["renderWait"], "insufficient")
        zero = idle.replace("0x03800000", "0x00000000")
        self.assertEqual(summarize(HEADER + zero)["copyHeader"], "zero")

    def test_ambiguous_and_unsupported(self):
        self.assertEqual(summarize("Other GPU\n" + COPY), {"scope": "insufficient"})
        self.assertEqual(summarize(HEADER + COPY * 2)["copy"], "insufficient")
        for bad in (COPY.replace("0x80", "0x40"), COPY.replace("0x80", "0x1000"),
                    COPY + "GFXREG_BLTDEBUG_BCS_IPEHR: 0x0e009002"):
            self.assertEqual(summarize(HEADER + bad)["copyHeader"], "insufficient")

    def test_wait_requires_matching_marker_and_table(self):
        sample = wait_report()
        self.assertEqual(summarize(sample)["renderWait"], "goal-returned-later-submission-outstanding")
        for bad in (sample.replace("24: 0x4 0x3", "24: 0x4 0x2"),
                    sample.replace("63: ", "62: "), sample.replace("0x00000004 :", "0x00000008 :"),
                    sample.replace("0x00000003", "0x00000004"), sample.replace("AubList", "missing"),
                    sample.replace("0x2600", "0x2640").replace("0x00002600", "0x00002640"),
                    sample.replace("Dumping RCS", "Dumping BCS")):
            self.assertEqual(summarize(bad)["renderWait"], "insufficient")

    def test_wait_requires_consistent_completion_packets(self):
        old = (0x7a000004, 0x104598)
        new = (0x7a000204, 0x20104594)
        self.assertEqual(summarize(wait_report(new, new))["renderWait"],
                         "goal-returned-later-submission-outstanding")
        for pair in ((old, new), (new, old), (old, (old[0], new[1])),
                     (new, (new[0], old[1])), (new, (new[0], new[1] | 8))):
            self.assertEqual(summarize(wait_report(*pair))["renderWait"], "insufficient")
        for bad in (wait_report().replace("0x00000005", "0x00000004").replace(" 0x5 ", " 0x4 "),
                    wait_report().replace("0x00000004 :", "0x00000004 : junk "),
                    wait_report().replace("0x00000003\n", "0x00000003 extra\n")):
            self.assertEqual(summarize(bad)["renderWait"], "insufficient")

    def test_idle_tail_has_an_outstanding_render_stamp(self):
        # The words after the sampled tail must not be mistaken for executed work.
        packet = [0x7a000204, 0x50107021, 4096, 0, 0, 0,
                  0x7a000004, 0x104598, 8192 + 5 * 64, 0, 6, 0, 0x03800000]
        words = [0]*3 + packet + packet
        lines = [HEADER, "RCS Ring is: - idle", "BCS Ring is: - idle",
                 "GFXREG_RING_BUFFER_PRB0_HEAD: 0x40", "GFXREG_RING_BUFFER_PRB0_TAIL: 0x40",
                 "GFXREG_RING_BUFFER_PRB0_CTL: 0x7001", "GFXREG_RENDERDEBUG_IPEHR: 0x03800000"]
        lines.extend(f"{n}: 0x8 0x6" if n == 5 else f"{n}: 0x0 0x0" for n in range(64))
        lines.extend(["Dumping RCS ring buffer contents:", "Start Offset: 0x0",
                      "Head Offset : 0x3c", f"End Offset: {len(words)*4:#x}"])
        lines.extend(f"0x{i*4:08x} : 0x{value:08x}" for i, value in enumerate(words))
        lines.append("AubList -d " + " ".join(hex(value) for value in words))
        sample = "\n".join(lines)
        self.assertEqual(summarize(sample)["renderProgress"], "idle-tail-returned-later-stamp-outstanding")
        for dw0, dw1 in ((0x7a000204, 0x20104594), (0x7a000004, 0x20104594),
                         (0x7a000204, 0x104598), (0x7a000204, 0x20104595)):
            changed = sample.replace("0x7a000004", hex(dw0)).replace("0x00104598", f"{dw1:#010x}")
            changed = changed.replace("0x104598", hex(dw1))
            expected = ("idle-tail-returned-later-stamp-outstanding"
                        if (dw0, dw1) == (0x7a000204, 0x20104594) else "insufficient")
            self.assertEqual(summarize(changed)["renderProgress"], expected)
        for old, new in [("0x8 0x6", "0x6 0x6"), ("0x8 0x6", "0x8 0x5"),
                         ("0x8 0x6", "0x3 0x6"), ("TAIL: 0x40", "TAIL: 0x48"),
                         ("0x3c", "0x38"), ("0x7001", "0x7000"),
                         ("5: 0x8", "4: 0x8"), ("9: 0x0", "9: 0x1"),
                         ("0x00002140", "0x00002144"), ("0x2140", "0x2144"),
                         ("BCS Ring is: - idle", "BCS Ring is: Appears hung")]:
            self.assertEqual(summarize(sample.replace(old, new, 1))["renderProgress"], "insufficient")
        conflict = sample + "\nGFXREG_RENDERDEBUG_IPEHR: 0x0"
        self.assertEqual(summarize(conflict)["renderProgress"], "insufficient")

    def test_cli_groups_and_redacts(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "private-user.gpuRestart"
            path.write_text(HEADER + COPY, encoding="utf-8")
            command = [sys.executable, "-B", str(SCRIPT), "--json", str(path)]
            result = subprocess.run(command + [str(path)], capture_output=True, text=True, check=True)
            group, = json.loads(result.stdout)["groups"]
            self.assertEqual(group["reports"], 2)
            self.assertNotIn("private-user", result.stdout)
            self.assertNotIn("0x", result.stdout)
            for bad in ("--private-user", str(path.with_name("missing-private-user.gpuRestart"))):
                result = subprocess.run(command + [bad], capture_output=True, text=True)
                self.assertEqual(result.returncode, 2)
                self.assertFalse(result.stdout)
                self.assertNotIn("private-user", result.stderr)


if __name__ == "__main__":
    unittest.main()
