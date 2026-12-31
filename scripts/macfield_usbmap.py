"""Count USB map declarations in a copy. Personalities need not match live hardware."""
from macfield_efi import _version
from macfield_payload import _info, _inspect, _parts

TOOLBOX = "com.dhinakg.USBToolBox.kext"
UNKNOWN = "usb-map-unverified"
MISMATCH = "usb-map-description-mismatch"


def _selected(row, target):
    if not isinstance(row, dict) or type(row.get("Enabled")) is not bool:
        raise ValueError
    if not row["Enabled"] or row.get("Arch") == "i386":
        return False
    low, high = row.get("MinKernel", ""), row.get("MaxKernel", "")
    minimum = _version("0" if low == "" else low)
    maximum = _version("999.999.999" if high == "" else high)
    if row.get("Arch", "Any") not in ("Any", "x86_64") or not minimum or not maximum or minimum > maximum:
        raise ValueError
    return minimum <= target <= maximum


def _number(value):
    if isinstance(value, bytes) and len(value) == 4:
        value = int.from_bytes(value, "little")
    if type(value) is int and 1 <= value <= 255:
        return value


def _controller(properties, review):
    ports = properties.get("ports")
    if not isinstance(ports, dict) or not 1 <= len(ports) <= 255:
        review.add(UNKNOWN)
        return None
    # port-count describes the address range, which may have gaps.
    upper = _number(properties.get("port-count"))
    if "port-count" in properties and upper is None:
        review.add(MISMATCH)
    declared = {}
    for item in ports.values():
        index = _number(item.get("port")) if isinstance(item, dict) else None
        if index is None:
            review.add(MISMATCH)
            continue
        if upper and index > upper:
            review.add(MISMATCH)
        connector = item.get("UsbConnector")
        # USB mapping convention: 0xff (proprietary) marks an internal connection.
        kind = "unknownConnector"
        if type(connector) is int:
            if connector == 255:
                kind = "internal"
            elif 0 <= connector <= 10:
                kind = "external"
        if index in declared:
            review.add("usb-map-duplicate-port")
            if declared[index] != kind:
                review.add(MISMATCH)
                kind = "unknownConnector"
        declared[index] = kind
    if len(declared) > 15:
        review.add("usb-map-over-15")
    return list(declared.values()) or None


def inspect_usbmap(config, oc, darwin):
    target = _version(darwin)
    kernel = config.get("Kernel") if isinstance(config, dict) else None
    rows = kernel.get("Add") if isinstance(kernel, dict) else None
    if oc is None or not target or not target[0] or not isinstance(rows, list) or len(rows) > 512:
        return dict(mode="unknown", review=[UNKNOWN])
    review, maps = set(), []
    driver = injector = default = False
    for row in rows:
        try:
            if not _selected(row, target):
                continue
            bundle = _parts(row.get("BundlePath"))
            if not bundle[-1].lower().endswith(".kext"):
                raise ValueError
            info = _inspect(oc, ["Kexts", *bundle, *_parts(row.get("PlistPath"))], _info)
            if not isinstance(info, dict):
                raise ValueError
            driver |= info["CFBundleIdentifier"] == TOOLBOX
            personalities = info.get("IOKitPersonalities", {})
            if not isinstance(personalities, dict) or len(personalities) > 512:
                raise ValueError
            for personality in personalities.values():
                if not isinstance(personality, dict):
                    raise ValueError
                utb = personality.get("IOClass") == "USBToolBox"
                provider = personality.get("IOProviderClass")
                if not utb and not (isinstance(provider, str) and provider.startswith(
                        ("AppleUSBXHCI", "AppleUSBEHCI", "AppleUSBHostController"))):
                    continue
                injector |= utb
                props = personality.get("IOProviderMergeProperties", personality)
                if not isinstance(props, dict):
                    raise ValueError
                if "ports" in props:
                    ports = _controller(props, review)
                    if ports:
                        maps.append(ports)
                elif utb and provider == "IOPCIDevice" and personality.get("IOPCIClassMatch") == "0x0c030000&0xffff0000":
                    default = True
                elif utb:
                    review.add(UNKNOWN)
        except (OSError, ValueError):
            review.add(UNKNOWN)
    if injector and not driver:
        review.add("usb-map-missing-toolbox")
    if default and maps:
        review.add("usb-map-mixed")
    result = dict(mode="explicit" if maps else "default" if default else "unknown")
    if maps:
        result.update(controllers=len(maps), ports=sum(map(len, maps)), maxPortsPerController=max(map(len, maps)))
        for kind in ("internal", "external", "unknownConnector"):
            result[kind] = sum(ports.count(kind) for ports in maps)
    elif not default:
        review.add(UNKNOWN)
    result["review"] = sorted(review)
    return result
