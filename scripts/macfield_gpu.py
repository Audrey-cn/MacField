#!/usr/bin/env python3
"""Summarize saved UHD 770 GPU restart reports without exporting raw fields."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

UNKNOWN = "insufficient"
WAIT = 0x0e009002
# The cache workaround changes both control words of the write only.
STAMP_WRITES = ((0x7a000004, 0x104598), (0x7a000204, 0x20104594))


def register(text, name):
    values = re.findall(rf"\bGFXREG_{name}\s*:\s*(0x[0-9a-f]{{1,8}})[ \t]*\r?$", text, re.I | re.M)
    return int(values[0], 16) if len(values) == 1 else None


def ring(text, engine):
    lines = re.findall(rf"^{engine} Ring is:([^\n]*)", text, re.M)
    if len(lines) == 1:
        stopped = "Appears hung" in lines[0]
        idle = bool(re.search(r"\bidle\b", lines[0]))
        if stopped != idle:
            return "stopped" if stopped else "idle"
    return UNKNOWN


def copy_details(text, state):
    prefix = "RING_BUFFER_BCS_RING_"
    head, tail, control = (register(text, prefix + name) for name in ("HEAD", "TAIL", "CTL"))
    header = register(text, "BLTDEBUG_BCS_IPEHR")
    if None in (head, tail, control, header):
        return UNKNOWN, UNKNOWN
    head &= 0x1ffffc
    tail &= 0x1ffff8
    if max(head, tail) >= (control & 0x1ff000) + 4096:
        return UNKNOWN, UNKNOWN
    position = "equal" if head == tail else "different"
    if header == 0:
        return "zero", position
    if (state, position, header) == ("stopped", "different", WAIT):
        return "semaphore-wait", position
    if (state, position, header) == ("idle", "equal", 0x03800000):
        return "report-head", position
    return UNKNOWN, position


def stamp_table(text):
    rows = re.findall(r"^ *(\d{1,2}):[ \t]+(0x[0-9a-f]{1,8})[ \t]+(0x[0-9a-f]{1,8})(?:[ \t]+<- BUSY)?[ \t]*\r?$",
                      text, re.M | re.I)
    if [int(n) for n, _, _ in rows] == list(range(64)):
        return [(int(sent, 16), int(returned, 16)) for _, sent, returned in rows]
    return []


def render_window(text):
    # A printed label alone cannot establish who owns a shared dump.
    parts = re.findall(r"^Dumping RCS ring buffer contents:(.*?)^AubList -d ([^\n]*)",
                       text, re.M | re.S)
    if len(parts) != 1 or text.count("Dumping ") != 1:
        return []
    body, aub = parts[0]
    bounds = re.findall(r"(Start|End) Offset\s*:\s*(0x[0-9a-f]{1,8})[ \t]*\r?$", body, re.M)
    if [label for label, _ in bounds] != ["Start", "End"]:
        return []
    start, end = (int(value, 16) for _, value in bounds)
    rows = re.findall(r"^0x([0-9a-f]{8}) : 0x([0-9a-f]{8})(?:[ \t]+<---- RING HEAD POINTER \(PRB0_HEAD\))?[ \t]*\r?$", body, re.M)
    if len(rows) != len(re.findall(r"^[ \t]*0x", body, re.M | re.I)):
        return []
    if not 0 <= start < end <= 32768 or end - start != 4 * len(rows):
        return []
    if any(int(offset, 16) != start + 4 * i for i, (offset, _) in enumerate(rows)):
        return []
    words = [int(value, 16) for _, value in rows]
    tokens = aub.split()
    if not all(re.fullmatch(r"0x[0-9a-f]{1,8}", token) for token in tokens):
        return []
    return words if words == [int(token, 16) for token in tokens] else []


def completion(packet):
    """Validate both PIPE_CONTROL commands and the report-head instruction."""
    scratch, address, value = packet[2], packet[8], packet[10]
    write = tuple(packet[6:8])
    if not scratch or scratch % 4096 or write not in STAMP_WRITES:
        return None
    if packet != [0x7a000204, 0x50107021, scratch, 0, 0, 0,
                  *write, address, 0, value, 0, 0x03800000]:
        return None
    slot, extra = divmod(address - scratch - 4096, 64)
    if not extra and 0 <= slot < 24:
        return scratch, slot, value, write
    return None


def render_wait(text, stamps):
    """Recognize the bracketed render wait, not an arbitrary matching payload."""
    words = render_window(text)
    if not stamps or words.count(WAIT) != 1:
        return UNKNOWN
    index = words.index(WAIT)
    marker = words[index - 6:index + 5]
    if index < 6 or len(marker) != 11:
        return UNKNOWN
    goal, slot = marker[4:6]
    if not 24 <= slot <= 31:
        return UNKNOWN
    # Both completion packets must anchor the same scratch and stamp pages.
    completions = []
    for i in range(len(words) - 12):
        match = completion(words[i:i + 13])
        if match and match[1] == 1:
            completions.append((i, match))
    if len(completions) != 2:
        return UNKNOWN
    (before, first), (after, second) = completions
    base, _, last, write = second
    if before + 13 > index - 6 or index + 5 > after:
        return UNKNOWN
    if first != (base, 1, (last - 1) % (1 << 32), write) or last != stamps[1][1]:
        return UNKNOWN
    page = base + 4096
    if marker != [0x7a000004, 0x4000, page + 4096 + 64, 0, goal, slot,
                  WAIT, goal, page + slot * 64, 0, 0x03800000]:
        return UNKNOWN
    sent, returned = stamps[slot]
    if 0 < goal == returned < sent:
        return "goal-returned-later-submission-outstanding"
    return UNKNOWN


def render_progress(text, stamps, render, copy):
    """Recognize a returned write at an empty tail with a later outstanding stamp.

    No search for packet-like data beyond HEAD. A post-reset sample can include
    recovery writes, so this does not identify a failed instruction or app.
    """
    if not stamps or (render, copy) != ("idle", "idle"):
        return UNKNOWN
    prefix = "RING_BUFFER_PRB0_"
    head, tail, ctl = (register(text, prefix + key) for key in ("HEAD", "TAIL", "CTL"))
    # Only the non-wrapping, enabled 32 KiB window observed on this build.
    if head is None or head != tail or not 52 <= head < 32768 or head % 8 or ctl != 0x7001:
        return UNKNOWN
    headers = re.findall(r"\bGFXREG_RENDERDEBUG_IPEHR\s*:\s*(0x[0-9a-f]{1,8})[ \t]*\r?$", text, re.I | re.M)
    if not 1 <= len(headers) <= 2 or any(int(v, 16) != 0x03800000 for v in headers):
        return UNKNOWN
    words = render_window(text)
    starts = re.findall(r"^\s*Start Offset\s*:\s*(0x[0-9a-f]{1,8})[ \t]*\r?$", text, re.M)
    cursors = re.findall(r"^\s*Head Offset\s*:\s*(0x[0-9a-f]{1,8})(?:[ \t]+\(Adjusted to previous instruction\))?[ \t]*\r?$", text, re.M)
    if len(starts) != 1 or len(cursors) != 1 or int(cursors[0], 16) != head - 4:
        return UNKNOWN
    end = (head - int(starts[0], 16)) // 4
    if not 13 <= end <= len(words) or int(starts[0], 16) % 4:
        return UNKNOWN
    match = completion(words[end - 13:end])
    if not match:
        return UNKNOWN
    _, slot, value, _ = match
    sent, returned = stamps[slot]
    outstanding = [i for i, (a, b) in enumerate(stamps[:60]) if a != b]
    if outstanding == [slot] and value == returned and 0 < (sent - returned) % (1 << 32) < (1 << 31):
        return "idle-tail-returned-later-stamp-outstanding"
    return UNKNOWN


def summarize(text):
    header = text[:1400]
    if not re.search(r"\b25G342\b", header) or not re.search(r"\bIntel UHD Graphics 770\b", header):
        return {"scope": UNKNOWN}
    render, copy = ring(text, "RCS"), ring(text, "BCS")
    copy_header, position = copy_details(text, copy)
    stamps = stamp_table(text)
    return {
        "scope": "uhd770-25G342",
        "render": render,
        "copy": copy,
        "renderHeader": "csr-base" if register(text, "RENDERDEBUG_IPEHR") == 0x61040001 else UNKNOWN,
        "copyHeader": copy_header,
        "copyHeadTail": position,
        "renderWait": render_wait(text, stamps),
        "renderProgress": render_progress(text, stamps, render, copy),
        "stampTable": ("different" if any(a != b for a, b in stamps[:60]) else "equal")
        if stamps else UNKNOWN,
    }


class ReportParser(argparse.ArgumentParser):
    def error(self, message):
        # argparse normally echoes unknown arguments, which can contain paths.
        self.exit(2, "Expected [--json] REPORT [REPORT ...].\n")


def main():
    parser = ReportParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("reports", nargs="+", type=Path, metavar="REPORT")
    args = parser.parse_args()
    groups = Counter()
    for path in args.reports:
        try:
            if path.suffix != ".gpuRestart" or not path.is_file():
                raise ValueError()
            text = path.read_text(encoding="utf-8")
        except (OSError, ValueError):
            parser.exit(2, "Expected readable local .gpuRestart files.\n")
        groups[tuple(summarize(text).items())] += 1
    rows = [dict(fields, reports=count) for fields, count in groups.items()]
    if args.json:
        print(json.dumps({"groups": rows}))
    else:
        for row in rows:
            print(" ".join(f"{key}={value}" for key, value in row.items()))
        print("Counts are input reports, not independent failures.")


if __name__ == "__main__":
    main()
