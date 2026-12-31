"""Compare complete shader output buffers offline. Print only aggregate results."""
import argparse
import csv
from itertools import zip_longest
from pathlib import Path
import re
import sys


def sample():
    path = Path(__file__).parent / "evidence" / "shader.csv"
    keys = ("m1_native", "uhd770_lowered", "m1_native_8_contributors")
    buffers = [bytearray() for _ in keys]
    with path.open(encoding="utf-8", newline="") as stream:
        rows = csv.DictReader(stream, strict=True)
        for row in rows:
            if int(row["byte_offset"]) != len(buffers[0]) or None in row:
                raise ValueError
            for key, buffer in zip(keys, buffers):
                if not re.fullmatch("[0-9a-fA-F]{32}", row[key]):
                    raise ValueError
                buffer.extend(bytes.fromhex(row[key]))
    if len(buffers[0]) != 5920:
        raise ValueError
    return buffers


def compare(label, reference, candidate):
    first = None
    different = 0
    for offset, (a, b) in enumerate(zip_longest(reference, candidate)):
        if a != b:
            if first is None:
                first = offset
            different += 1
    same = max(len(reference), len(candidate)) - different
    print(f"{label} reference={len(reference)} candidate={len(candidate)} "
          f"same={same} different={different} first_offset={first if first is not None else 'none'}")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.exit(2, "Invalid arguments. See --help.\n")


def main():
    parser = Parser(prog="compare_shader.py", description=__doc__, allow_abbrev=False)
    parser.add_argument("files", nargs="*", type=Path, metavar="FILE",
                        help="reference then candidate, or omit both for the bundled sample")
    parser.add_argument("--control", type=Path, help="reference output under matched conditions")
    args = parser.parse_args()
    if args.files:
        if len(args.files) != 2:
            return invalid()
        reference, candidate = (path.read_bytes() for path in args.files)
        control = args.control.read_bytes() if args.control else None
    elif args.control:
        return invalid()
    else:
        reference, candidate, control = sample()
    if not reference or not candidate or (control is not None and not control):
        return invalid()
    compare("full_width" if not args.files else "original", reference, candidate)
    if control is not None:
        compare("control", control, candidate)
    return 0


def invalid():
    print("Expected two nonempty raw buffers or a valid bundled sample.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, csv.Error):
        sys.exit(invalid())
