"""Recompute the published comparisons offline, without loading Metal or a model."""
import csv
import re
from decimal import Decimal
from hashlib import sha256
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parent / "evidence"


def rows(name):
    with (ROOT / (name + ".csv")).open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def shaders():
    blocks = rows("shader")
    if [int(b["byte_offset"]) for b in blocks] != list(range(0, 5920, 16)):
        raise ValueError("Missing shader block")

    def payload(key):
        return b"".join(bytes.fromhex(b[key]) for b in blocks)

    native, control = payload("m1_native"), payload("m1_native_8_contributors")
    intel = payload("uhd770_lowered")
    if len(intel) != 5920 or len(native) != len(intel) or payload("m1_lowered") != native:
        raise ValueError("Unexpected size or M1 translation mismatch")
    diff = {i for i, (a, b) in enumerate(zip(native, intel)) if a != b}
    # float4 outF[128] starts at byte 2560. Each .z occupies bytes 8–11.
    z = {2560 + 16 * i + j for i in range(128) for j in range(8, 12)}
    if len(diff) != 384 or diff - z or control != intel:
        raise ValueError("Unexpected reduction or control result")
    print(f"Shader: {len(intel) - len(diff)}/{len(intel)} full width, {len(control)}/{len(intel)} controlled")
    print("Intel and M1 control SHA-256:", sha256(intel).hexdigest())


def texture_rate(record):
    ms = record["gpu_ms"]
    gbs = record["effective_gbs"]
    if not (re.fullmatch(r"[0-9]+\.[0-9]{3}", ms or "")
            and re.fullmatch(r"[0-9]+\.[0-9]{4}", gbs or "")):
        raise ValueError("Invalid texture measurement")
    time, rate = Decimal(ms), Decimal(gbs)
    if time <= 0 or rate <= 0:
        raise ValueError("Nonpositive texture measurement")
    # Both displayed quantities are rounded. Check the product interval.
    dt, dr = Decimal("0.0005"), Decimal("0.00005")
    volume = Decimal(2 * 4096**2 * 4 * 16) / 10**6
    if not (time - dt) * (rate - dr) <= volume <= (time + dt) * (rate + dr):
        raise ValueError("GPU timing mismatch")
    return rate


def textures():
    records = rows("textures")
    if len(records) != 24:
        raise ValueError("Incomplete texture sample")
    for pattern in ("gradient", "noise"):
        selected = [r for r in records if r["pattern"] == pattern]
        if len({r["pixel_sha256"] for r in selected}) != 1:
            raise ValueError("Pixel digests differ")
        for descriptor in ("default", "lossless", "gpu_optimized_off"):
            group = [r for r in selected if r["descriptor"] == descriptor]
            if [r["policy"] for r in group] != ["off", "system", "system", "off"]:
                raise ValueError("Unexpected trial order")
            rates = [texture_rate(r) for r in group]
            a, b = median([rates[0], rates[3]]), median(rates[1:3])
            print(f"{descriptor} {pattern}: {a:.2f} -> {b:.2f} GB/s ({100*(b/a-1):+.1f}%)")


def texture_policy(records=None):
    if records is None:
        records = rows("texture-policy")
    patterns = ("gradient", "noise")
    digests = {r["pattern"]: r["pixel_sha256"] for r in rows("textures")}
    schedule = ("off", "system", "system", "off") * 3
    expected = {
        (str(run), policy, route, pattern)
        for run, policy in enumerate(schedule, 1)
        for route in (("default",) if policy == "off" else ("default", "adaptive"))
        for pattern in patterns
    }
    fields = {"run", "policy", "route", "pattern", "gpu_ms", "effective_gbs", "pixel_sha256"}
    rates = {}
    for r in records:
        if r.keys() != fields:
            raise ValueError("Unexpected texture policy columns")
        key = (r["run"], r["policy"], r["route"], r["pattern"])
        if key not in expected or key in rates:
            raise ValueError(f"Unexpected or repeated texture trial: {key}")
        if r["pixel_sha256"] != digests[r["pattern"]]:
            raise ValueError("Pixel digest mismatch")
        rates[key] = texture_rate(r)
    if rates.keys() != expected:
        raise ValueError("Incomplete texture policy sample")

    for pattern in patterns:
        def samples(policy, route):
            return [rates[str(run), policy, route, pattern]
                    for run, mode in enumerate(schedule, 1) if mode == policy]

        off = median(samples("off", "default"))
        default = samples("system", "default")
        adaptive = samples("system", "adaptive")
        system, tuned = median(default), median(adaptive)
        wins = sum(a > d for a, d in zip(adaptive, default))
        print(f"Texture policy {pattern} (GB/s): off/default {off:.4f}, "
              f"system/default {system:.4f} ({100*(system/off-1):+.1f}% vs off), "
              f"system/adaptive {tuned:.4f} ({100*(tuned/off-1):+.1f}% vs off, "
              f"{100*(tuned/system-1):+.1f}% vs system/default), "
              f"adaptive wins {wins}/{len(default)}")


def shadows():
    before = after = count = 0
    for r in rows("shadows"):
        count += int(r["dispatches"])
        groups = int(r["dispatches"]) * int(r["groups_per_dispatch"])
        before += groups * int(r["before_x"]) * int(r["before_y"])
        after += groups * int(r["after_x"]) * int(r["after_y"])
    print(f"Shadow dispatches: {count}, threads {before} -> {after} (+{after-before})")


def inference():
    for r in rows("inference"):
        prompt = 1000 * int(r["prompt_tokens"]) / float(r["prompt_ms"])
        decode = 1000 * int(r["decode_evals"]) / float(r["decode_ms"])
        print(f"{r['backend']} prompt {prompt:.2f}, decode {decode:.2f} tokens/s")
    for r in rows("generation"):
        if r["metal_ids_sha256"] != r["fp_reference_ids_sha256"] or r["metal_ids_sha256"] == r["cpu_ids_sha256"]:
            raise ValueError("Unexpected generated ID digest comparison")
        print(f"{r['generated_ids']} IDs: reference digest matches Metal, reported first CPU difference at index {r['first_difference_zero_based']}")


if __name__ == "__main__":
    shaders()
    textures()
    texture_policy()
    shadows()
    inference()
