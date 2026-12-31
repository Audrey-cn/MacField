"""Convert local inference timings to shareable rates without reading logs."""

import argparse
import csv
import math
from pathlib import Path


def rate(count, duration, unit, label):
    count = int(count)
    elapsed = float(duration)
    if count <= 0 or elapsed <= 0 or not math.isfinite(elapsed):
        raise ValueError
    speed = count / elapsed * (1000 if unit == "ms" else 1)
    if not math.isfinite(speed) or speed <= 0:
        raise ValueError
    return f"{count} / {elapsed}{unit} = {speed:.6g} {label}/s"


def report(values, unit):
    prompt, prefill, evals, decode = values
    return (f"prefill {rate(prompt, prefill, unit, 'token')} | "
            f"decode {rate(evals, decode, unit, 'eval')}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", action="store_true",
                        help="both durations are in seconds (default: milliseconds)")
    parser.add_argument("values", nargs="*", metavar="NUMBER",
                        help="prompt_tokens prefill_time decode_evals decode_time "
                             "(omit all four to show bundled examples)")
    args = parser.parse_args()
    if not args.values and not args.seconds:
        with Path(__file__).with_name("evidence").joinpath("inference.csv").open(
                encoding="utf-8", newline="") as source:
            for row in csv.DictReader(source):
                values = [row[key] for key in
                          ("prompt_tokens", "prompt_ms", "decode_evals", "decode_ms")]
                print(f"sample {row['backend']} | {report(values, 'ms')}")
        return
    if len(args.values) != 4:
        parser.error("expected prompt_tokens prefill_time decode_evals decode_time")
    try:
        print(report(args.values, "s" if args.seconds else "ms"))
    except (ValueError, OverflowError):
        parser.error("counts must be positive integers and durations and rates "
                     "must be positive and finite")


if __name__ == "__main__":
    main()
