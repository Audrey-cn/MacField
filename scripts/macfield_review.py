"""Pair an optional offline copy with the same-kernel, allowlisted Intel snapshot."""
from pathlib import Path
import plistlib
import re
import stat
import sys

from macfield_acpi import inspect_acpi
from macfield_efi import KNOWN, analyze
from macfield_matrix import match
from macfield_payload import inspect_boot, inspect_payloads
from macfield_usbmap import inspect_usbmap
from macfield_versions import COMPARABLE, compare_versions

ROOT = Path(__file__).resolve().parents[1]
# Historical cases have no maintained copy for comparison.
REFERENCE = {"sv9": "cf-sv9-icl", "z690-5700xt": "z690-13900-rpl"}
MAJORS = {14: 23, 15: 24, 26: 25}
KERNEL = re.compile(r"(23|24|25)\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})")


def _config(path):
    """Directory selects payload checks. A single plist never authorizes sibling reads."""
    path = path.absolute()
    if sys.platform == 'darwin' and path.parts[1:2] in (('tmp',), ('var',)):
        path = Path('/private', *path.parts[1:])
    if path.resolve(strict=True) != path:
        raise ValueError
    oc = efi = None
    if path.is_dir():
        choices = [p for p in (path, path / "OC", path / "EFI/OC")
                   if (p / "config.plist").exists()]
        if len(choices) != 1:
            raise ValueError
        oc, = choices
        if oc != path:
            efi = oc.parent
        path = oc / "config.plist"
    meta = path.lstat()
    if (path.resolve(strict=True) != path or not stat.S_ISREG(meta.st_mode)
            or meta.st_size > 4 * 1024 * 1024):
        raise ValueError
    try:
        config = plistlib.loads(path.read_bytes())
    except Exception as err:
        raise ValueError from err
    if not isinstance(config, dict) or not isinstance(config.get("Kernel"), dict):
        raise ValueError
    return config, oc, efi


def review(report, path=None, darwin=None):
    result = {}
    loaded = kernel = None
    case = None
    if report and report["intel"] and "macField" in report:
        fields = report["macField"]
        if not isinstance(fields, dict):
            raise ValueError
        cpu, gpus, build = (fields.get("cpu", ""), fields.get("gpus", []), fields.get("osBuild", ""))
        major = report.get("osMajor")
        if (type(major) is not int or not isinstance(cpu, str) or len(cpu) > 100 or
                not isinstance(gpus, list) or len(gpus) > 32 or
                not all(isinstance(g, str) and re.fullmatch(r"[0-9a-fA-F]{4}:[0-9a-fA-F]{4}", g) for g in gpus)
                or not isinstance(build, str) or len(build) > 32):
            raise ValueError
        case = match(cpu, gpus, major, build)
        result["hardware"] = case
        raw = fields.get("darwin")
        if raw is not None:
            parsed = KERNEL.fullmatch(raw) if isinstance(raw, str) else None
            if not parsed or MAJORS.get(major) != int(parsed[1]) or (build and not build.startswith(parsed[1])):
                result["kernelConflict"] = True
                case.pop("sampleRequest", None)
                case.update(guide=None, capabilities=None, confidence="conflict", id=None, evidence=None, status=None)
            else:
                kernel = raw
                active = fields.get("loaded")
                if isinstance(active, list) and all(isinstance(x, str) and x in COMPARABLE for x in active):
                    loaded = set(active)
                    if {"whateverxe", "whatevergreen"} <= loaded:
                        result["driverConflict"] = True
    source = "selected-copy"
    if darwin and not KERNEL.fullmatch(darwin):
        raise ValueError
    if path is None:
        if not case or not kernel or case["confidence"] != "exact" or case["id"] not in REFERENCE:
            return result
        path = ROOT / "machines" / REFERENCE[case["id"]] / "efi/EFI"
        source = "repository-template"
        if not (path / "OC/config.plist").is_file():
            result["templateMissing"] = True
            return result
    config, oc, efi = _config(path)
    targets = [darwin or kernel] if darwin or kernel else ["24.6.0", "25.6.0"]
    template = source == "repository-template"
    if template:
        efi = None
    audit = dict(source=source, bootSource="unverified", payloads=oc is not None and not template, bootLoaderChecked=efi is not None,
                 targetBasis="explicit" if darwin else "report" if kernel else "examples", checks=[])
    tables = inspect_acpi(config, oc) if oc else []
    loader = inspect_boot(efi) if efi else []
    for target in targets:
        row = analyze(config, target)
        row.update(darwin=target, comparison=None, locations={})
        if "UEFI" not in config:
            row["review"].append("uefi-drivers-unverified")
        if not isinstance(config.get("ACPI"), dict) or not isinstance(config["ACPI"].get("Add"), list):
            row["review"].append("acpi-add-unverified")
        if oc:
            if template:
                # The public reference ships ACPI and config, without kext metadata.
                active = set(row["enabled"])
                default = {"usbtoolbox", "utbdefault"} <= active and not active & {"usbmap", "usbinjectall"}
                row["usbMap"] = dict(mode="default" if default else "unknown",
                                     review=["usb-map-unverified"], basis="config")
                files = []
            else:
                row["usbMap"] = inspect_usbmap(config, oc, target)
                files = inspect_payloads(config, oc, target, locations=row["locations"], known=KNOWN)
            for code in loader + tables + files:
                pending = code.endswith(("-missing", "-unreadable", "-oversize", "-unverified"))
                row["review" if pending else "issues"].append(code)
        if loaded is not None and target == kernel:
            expected = {name.removesuffix("-tahoe") for name in row["enabled"]} & COMPARABLE
            row["comparison"] = dict(copyOnly=sorted(expected - loaded), runtimeOnly=sorted(loaded - expected),
                                     common=sorted(expected & loaded))
            versions = fields.get("versions")
            if oc and isinstance(versions, dict):
                row["versions"] = compare_versions(config, None if template else oc, target,
                                                   {k: v for k, v in versions.items() if k in loaded})
        audit["checks"].append(row)
    result["efi"] = audit
    return result
