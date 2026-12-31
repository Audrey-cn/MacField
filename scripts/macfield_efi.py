"""Offline OpenCore checks for Intel Macs. Return only fixed diagnostics."""
import re

LILU_PLUGINS = {
    "whateverxe", "whatevergreen", "applealc", "virtualsmc", "nvmefix",
    "restrictevents", "hibernationfixup", "bluetoolfixup", "intelbtpatcher",
    "cputopologyrebuild", "brightnesskeys", "ecenabler",
}
KNOWN = LILU_PLUGINS | {
    "lilu", "fakesmc", "smcprocessor", "smcsuperio", "smcbatterymanager",
    "smclightsensor", "intelmausi", "intelbluetoothfirmware", "airportitlwm",
    "itlwm", "forbiddenitlwm", "forbiddenitlwm-tahoe", "btleadvfixup",
    "btleadvfixup-tahoe", "usbtoolbox", "utbdefault", "usbmap", "usbinjectall",
    "amfianchor", "amfianchorinjector", "simplehda", "voodoohda", "voodoohda-bl",
    "voodoops2controller", "voodooi2c", "voodoormi", "intelsstdmic",
}


def _version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,3}(?:\.[0-9]{1,3}){0,2}", value):
        return None
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (3 - len(parts))


def _identity(config, review):
    platform = config.get("PlatformInfo")
    if not isinstance(platform, dict):
        review.add("identity-unverified")
        return
    if platform.get("Automatic") is False:
        return
    generic = platform.get("Generic")
    if not isinstance(generic, dict):
        review.add("identity-unverified")
        return
    for key in ("SystemSerialNumber", "MLB", "SystemUUID", "ROM"):
        value = generic.get(key)
        if isinstance(value, str):
            normalized = value.strip().upper()
            if (normalized.startswith(("FILL_ME", "REPLACE", "CHANGE_ME"))
                    or not normalized.strip("0-X") or normalized == "DEFAULT"):
                review.add("template-identity")
        elif isinstance(value, bytes) and not any(value):
            review.add("template-identity")
        elif value is None:
            review.add("identity-unverified")


def _panel_hint(config):
    variables = config
    for key in ("NVRAM", "Add", "7C436110-AB2A-4BBB-A880-FE41995C9F82"):
        variables = variables.get(key)
        if not isinstance(variables, dict):
            return None
    args = variables.get("boot-args")
    if not isinstance(args, str):
        return None
    flags = args.split()
    hints = []
    if "-sv1-no-edp" in flags:
        hints.append("这项 SV1 专用设置仅适用于无内屏改装机。若目标机仍有内屏，请核对该设置的来源和用途。")
    if "-wex-no-edp" in flags:
        hints.append("WhateverXe 通用内屏设置仅适用于内屏实际不存在或已断开的机器。")
    if hints:
        hints.append("有内屏时，可对照固件、OpenCore 和桌面阶段的背光、图像与外屏状态。")
    return "".join(hints)


def analyze(config: dict, darwin: str) -> dict:
    issues, review, excluded = set(), set(), set()
    enabled, seen = [], set()
    target = _version(darwin)
    if not target or not target[0]:
        target = None
        review.add("invalid-darwin")
    kernel = config.get("Kernel")
    entries = kernel.get("Add") if isinstance(kernel, dict) else None
    if not isinstance(entries, list):
        issues.add("invalid-kernel-add")
        entries = []
    for entry in entries:
        if not isinstance(entry, dict) or type(entry.get("Enabled")) is not bool:
            issues.add("invalid-kext-entry")
            continue
        if not entry["Enabled"]:
            continue
        path = entry.get("BundlePath")
        if not isinstance(path, str) or not path.lower().endswith(".kext"):
            issues.add("invalid-kext-entry")
            continue
        path = path.replace("\\", "/").lower()
        name = path.rsplit("/", 1)[-1][:-5].replace("_", "-")
        arch = entry.get("Arch", "Any")
        if arch not in ("Any", "x86_64", "i386"):
            issues.add("invalid-kext-arch")
            continue
        low = entry.get("MinKernel", "")
        high = entry.get("MaxKernel", "")
        minimum = _version("0" if low == "" else low)
        maximum = _version("999.999.999" if high == "" else high)
        if minimum is None or maximum is None or minimum > maximum:
            issues.add("invalid-kext-range")
            continue
        if arch == "i386" or (target and not minimum <= target <= maximum):
            if name in KNOWN:
                excluded.add(name)
            continue
        if target is None:
            continue
        if path in seen or name in enabled:
            issues.add("duplicate-kext")
        seen.add(path)
        if name in KNOWN and name not in enabled:
            enabled.append(name)

    active = set(enabled)
    if {"whateverxe", "whatevergreen"} <= active:
        issues.add("graphics-conflict")
    if {"virtualsmc", "fakesmc"} <= active:
        issues.add("smc-conflict")
    if "itlwm" in active and active & {"airportitlwm", "forbiddenitlwm", "forbiddenitlwm-tahoe"}:
        issues.add("wifi-conflict")
    if active & LILU_PLUGINS:
        if "lilu" not in active:
            issues.add("missing-lilu")
        elif any(name in LILU_PLUGINS for name in enabled[:enabled.index("lilu")]):
            issues.add("lilu-order")
    if isinstance(kernel, dict):
        quirks = kernel.get("Quirks")
        if isinstance(quirks, dict) and quirks.get("DisableLinkeditJettison") is False and "lilu" in active:
            review.add("linkedit-jettison")
    if "UEFI" in config:
        uefi = config["UEFI"]
        drivers = uefi.get("Drivers") if isinstance(uefi, dict) else None
        if not isinstance(drivers, list) or any(not isinstance(d, dict) or
                type(d.get("Enabled")) is not bool or not isinstance(d.get("Path"), str) for d in drivers):
            review.add("uefi-drivers-unverified")
        elif not any(d["Enabled"] and d["Path"].replace("\\", "/").split("/")[-1].lower() == "openruntime.efi"
                     for d in drivers):
            issues.add("openruntime-disabled")
    _identity(config, review)
    result = {"issues": sorted(issues), "review": sorted(review),
              "enabled": enabled, "excluded": sorted(excluded - active)}
    hint = _panel_hint(config)
    if hint:
        result["panelHint"] = hint
    return result
