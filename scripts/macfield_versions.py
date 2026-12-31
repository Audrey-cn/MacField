"""Compare allowlisted kext metadata only. A version cannot identify the boot source."""
import re

from macfield_efi import analyze
from macfield_payload import _info, _inspect, _parts

IDENTIFIERS = {identifier.rsplit(".", 1)[1]: identifier for identifier in (
    "as.vit9696.lilu", "as.vit9696.virtualsmc", "org.b00t0x.whateverxe",
    "as.vit9696.whatevergreen", "as.vit9696.applealc", "cn.laobamac.simplehda",
    "as.acidanthera.mieze.intelmausi", "com.zxystd.intelbtpatcher",
    "com.zxystd.airportitlwm", "com.zxystd.itlwm", "com.retropineaple.forbiddenitlwm",
)}
COMPARABLE = frozenset(IDENTIFIERS)
VERSION = re.compile(r"([0-9]{1,4}(?:\.[0-9]{1,3}){0,2})((?:d|a|b|fc|f)[0-9]{1,3})?")


def valid_version(value):
    return isinstance(value, str) and VERSION.fullmatch(value) is not None


def _key(version):
    # kmutil can spell a short CFBundleVersion with trailing zero components.
    numbers, stage = VERSION.fullmatch(version).groups()
    return tuple(map(int, (numbers.split(".") + ["0", "0"])[:3])), stage


def _copy_version(oc, entry, name):
    try:
        parts = ["Kexts", *_parts(entry["BundlePath"]), *_parts(entry.get("PlistPath"))]
        info = _inspect(oc, parts, _info)
    except (OSError, ValueError):
        return None
    if isinstance(info, dict) and info["CFBundleIdentifier"].lower() == IDENTIFIERS[name]:
        return info.get("CFBundleVersion")


def compare_versions(config, oc, darwin, versions):
    result = dict(matched=[], different=[], unverified=[])
    kernel = config.get("Kernel")
    rows = kernel.get("Add") if isinstance(kernel, dict) else None
    if not isinstance(rows, list) or len(rows) > 512:
        return result
    selected = {}
    for row in rows:
        # Reuse the same Enabled, Arch, MinKernel and MaxKernel decisions as the report.
        active = analyze({"Kernel": {"Add": [row]}}, darwin)["enabled"]
        if active:
            name = active[0].removesuffix("-tahoe")
            if name in COMPARABLE:
                selected[name] = row if name not in selected else None
    for name, entry in sorted(selected.items()):
        runtime = versions.get(name) if isinstance(versions, dict) else None
        if entry is None or oc is None or not valid_version(runtime):
            result["unverified"].append(name)
            continue
        copy = _copy_version(oc, entry, name)
        if not valid_version(copy):
            result["unverified"].append(name)
        elif _key(copy) == _key(runtime):
            result["matched"].append(name)
        else:
            result["different"].append(dict(name=name, copy=copy, runtime=runtime))
    return result
