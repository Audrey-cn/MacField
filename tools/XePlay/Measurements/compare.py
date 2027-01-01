"""Compare two launches by drawable presentation, or replay published aggregates."""
import argparse
import json
from pathlib import Path


def window(run):
    frames = run["frames"]
    if not isinstance(frames, list) or not frames:
        raise ValueError("expected a nonempty frame list")
    eligible, shown = set(), {}
    previous = 0
    for n, frame in enumerate(frames, 1):
        if type(frame["eligible"]) is not bool:
            raise ValueError("expected boolean eligibility")
        if frame["eligible"]:
            eligible.add(n)
        stamp = frame["presented_ns"]
        if stamp is None:
            continue
        if type(stamp) is not int or stamp < 0 or (stamp and stamp <= previous):
            raise ValueError("invalid or nonmonotonic presentation")
        if stamp:
            shown[n] = previous = stamp
    counts = dict(frames=len(frames), positive_presented=len(shown),
                  missing_timing=sum(f["presented_ns"] is None for f in frames))
    counts["zero_presented"] = len(frames) - len(shown) - counts["missing_timing"]
    return eligible, shown, counts


def compare(direct, candidate):
    left, a, baseline = window(direct)
    right, b, trial = window(candidate)
    common = left & right
    gaps = [], []
    opportunities = 0
    for start in sorted(n for n in common if n - 1 not in common):
        end = start
        while end + 1 in common:
            end += 1
        anchors = [n for n in range(start, end + 1) if n in a and n in b]
        if len(anchors) < 2:
            continue
        first, last = anchors[0], anchors[-1]
        opportunities += last - first
        for intervals, shown in zip(gaps, (a, b)):
            times = [shown[n] for n in range(first, last + 1) if n in shown]
            intervals.extend(y - x for x, y in zip(times, times[1:]))

    for summary, intervals in zip((baseline, trial), gaps):
        count = len(intervals)
        if count < 30 or count * 2 < opportunities:
            raise ValueError("insufficient display coverage")
        intervals.sort()
        summary.update(opportunities=opportunities, samples=count,
                       elapsed_ms=sum(intervals) / 1e6,
                       over_25ms=sum(ns > 25_000_000 for ns in intervals))
        for p in (95, 99):
            summary[f"p{p}_ms"] = intervals[(count * p - 1) // 100] / 1e6
    return rates([dict(direct=baseline, candidate=trial)], "candidate")


def rates(pairs, mode):
    result = {"pairs": [], "pooled": {}}
    for pair in pairs:
        row = {}
        for key in ("direct", mode):
            stats = pair[key]
            row[key] = dict(stats, fps=1000 * stats["samples"] / stats["elapsed_ms"])
        row["change_pct"] = 100 * (row[mode]["fps"] / row["direct"]["fps"] - 1)
        result["pairs"].append(row)
    pooled = result["pooled"]
    for key in ("direct", mode):
        count = sum(pair[key]["samples"] for pair in pairs)
        elapsed = sum(pair[key]["elapsed_ms"] for pair in pairs)
        pooled[key] = dict(samples=count, elapsed_ms=elapsed, fps=1000 * count / elapsed)
    pooled["change_pct"] = 100 * (pooled[mode]["fps"] / pooled["direct"]["fps"] - 1)
    return result


def replay():
    data = json.loads(Path(__file__).with_name("observations.json").read_text())
    timing = data["timing"]
    result = rates(timing["pairs"], "icb")
    result["runs"] = timing["runs"]
    result["order"] = timing["order"]
    result["callbacks"] = sum(r["positive_presented"] + r["zero_presented"]
                              for r in timing["runs"].values())
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runs", nargs="*", type=Path, help="direct and candidate JSON files")
    args = parser.parse_args()
    if len(args.runs) not in (0, 2):
        parser.error("provide two files or omit both to replay observations")
    try:
        result = compare(*(json.loads(path.read_text()) for path in args.runs)) if args.runs else replay()
        print(json.dumps(result, indent=2, allow_nan=False))
    except (OSError, ValueError, KeyError, TypeError, OverflowError) as error:
        parser.error(str(error))
