"""Match reported hardware to a documented case, never to an EFI image."""

import json
from pathlib import Path
import re


def rows() -> list[dict]:
    path = Path(__file__).resolve().parents[1] / "machines/macfield-matrix.json"
    return json.loads(path.read_text(encoding="utf-8"))


def coverage() -> list[dict]:
    return _coverage(rows())


def _coverage(cases: list[dict]) -> list[dict]:
    result = []
    for generation in range(10, 15):
        ids = [row["id"] for row in cases if row["generation"] == generation]
        result.append(dict(generation=generation, ids=ids,
                           status="documented" if ids else "untested"))
    return result


def match(cpu: str, gpus: list[str], os_major: int, build: str = "") -> dict:
    model = re.fullmatch(
        r"(?:(1[0-4])th\s+Gen\s+)?(?:Intel(?:\(R\))?\s+)?(?:Core(?:\(TM\))?\s+)?"
        r"(i[3579]-(1[0-4])(?:\d{3}[A-Z]{0,2}|\d{2}G[147]))"
        r"(?:\s+CPU)?(?:\s+@\s*[\d.]+\s*GHz)?",
        cpu.strip(), re.IGNORECASE,
    )
    generation = int(model[3]) if model else None
    result = dict(generation=generation, family=None, id=None, confidence="unknown",
                  guide=None, evidence=None, status=None, capabilities=None)
    if not model:
        return result
    if model[1] and int(model[1]) != generation:
        result.update(generation=None, confidence="conflict")
        return result
    sku = model[2].upper()
    if generation == 10 and re.fullmatch(r"I[3579]-10\d{2}G[147]", sku):
        result["family"] = "Ice Lake"
    matrix = rows()
    cases = [row for row in matrix if row["cpu"].upper() == sku]
    if not cases:
        if any(row["generation"] == generation and row["status"] == "untested"
               for row in _coverage(matrix)):
            result["sampleRequest"] = dict(
                reason="generation-untested",
                fields=["model", "cpu", "gpus", "osBuild", "connector", "duration",
                        "observedResult", "untestedItems"],
                guidance="CONTRIBUTING.md",
                existingObservationsOnly=True,
                redactedExcerptOnly=True,
            )
        return result
    result["family"] = cases[0]["family"]
    devices = [gpu.strip().lower() for gpu in gpus]
    reported = set(devices)
    if len(reported) != len(devices):
        result["confidence"] = "conflict"
        return result
    matches = [row for row in cases if reported == set(row["gpus"])]
    if not matches:
        partial = any(reported < set(row["gpus"]) for row in cases)
        result["confidence"] = "partial" if partial else "conflict"
        return result
    versions = [row for row in matches if row["os_major"] == os_major]
    if not versions:
        result["confidence"] = "os_mismatch"
    elif not build.strip():
        result["confidence"] = "build_unknown"
    else:
        exact = [row for row in versions if row["build"].upper() == build.strip().upper()]
        if len(exact) > 1:
            result["confidence"] = "conflict"
            return result
        if exact:
            case = exact[0]
            result.update(confidence="exact", guide=case["guide"],
                          capabilities=case["capabilities"])
            versions = exact
        else:
            result["confidence"] = "build_mismatch"
    candidates = versions or matches
    if len(candidates) == 1:
        case = candidates[0]
        result.update(id=case["id"], status=case["status"], evidence=case["evidence"])
    return result
