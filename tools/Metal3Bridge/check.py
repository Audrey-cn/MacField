"""Recompute the published comparisons offline, without loading Metal or a model."""
import csv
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
            rates = [float(r["effective_gbs"]) for r in group]
            for r, rate in zip(group, rates):
                # GPU time is rounded to 0.001 ms and rates to 0.0001 GB/s.
                if abs(float(r["gpu_ms"]) - 2 * 4096**2 * 4 * 16 / rate / 1e6) > 0.001:
                    raise ValueError("GPU timing mismatch")
            a, b = median([rates[0], rates[3]]), median(rates[1:3])
            print(f"{descriptor} {pattern}: {a:.2f} -> {b:.2f} GB/s ({100*(b/a-1):+.1f}%)")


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
    shadows()
    inference()
