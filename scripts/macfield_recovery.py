"""Interpret bounded, anonymous XeControl observations. Never perform a recovery."""
from datetime import datetime
import re

import macfield_boot
import macfield_flicker
import macfield_wake
from macfield_versions import COMPARABLE, valid_version

USB = {"usbControllers": "控制器", "usbHostPorts": "直属逻辑端口", "usbDevices": "设备",
       "usbHIDInterfaces": "HID 接口", "usbMaxPortsPerController": "单控制器最大端口数"}
SLEEP = ("sleep", "wake", "darkWake")
ROUTE = {"ready": "就绪", "none": "未选中", "offline": "离线", "noStream": "方向无流", "unknown": "未知"}
TRANSPORT = {"builtIn": "内建", "hdmi": "HDMI", "displayPort": "DisplayPort", "usb": "USB",
             "bluetooth": "蓝牙", "airPlay": "AirPlay", "virtual": "虚拟", "aggregate": "聚合",
             "pci": "PCI", "other": "其他", "unknown": "未知"}
LINK = {"running": "运行中", "up": "已启用但未运行", "down": "未运行", "absent": "未枚举", "unknown": "未知"}
POWER = {"on": "开启", "off": "关闭", "unknown": "未知"}


def _facts(report):
    if not report or report.get("intel") is not True:
        return {}
    raw = report.get("macField", {})
    if not isinstance(raw, dict):
        raise ValueError
    result = {}
    result["panel"] = macfield_flicker.mode(raw.get("panel"))
    for section, keys in (("usb", USB), ("sleep", SLEEP)):
        data = raw.get(section, {})
        if isinstance(data, dict):
            result[section] = {k: data[k] for k in keys if type(data.get(k)) is int and 0 <= data[k] <= 1_000_000}
    for section, options in (("audio", {"defaultOutput": ROUTE, "defaultInput": ROUTE, "outputTransport": TRANSPORT}),
                             ("radio", {"network": LINK, "awdl": LINK, "wifi": POWER, "bluetooth": ("present", "unknown")})):
        data = raw.get(section, {})
        if not isinstance(data, dict):
            continue
        result[section] = {k: data[k] for k, allowed in options.items()
                           if isinstance(data.get(k), str) and data[k] in allowed}
        if section == "audio":
            for key in ("devices", "inputs", "outputs", "liveOutputs"):
                value = data.get(key)
                if isinstance(value, str) and re.fullmatch("[0-9]{1,4}", value):
                    result[section][key] = int(value)
    versions = raw.get("versions")
    loaded = raw.get("loaded")
    if isinstance(versions, dict) and isinstance(loaded, list) and len(loaded) <= len(COMPARABLE):
        result["versions"] = {k: v for k,v in versions.items() if k in COMPARABLE and k in loaded and valid_version(v)}
    elapsed = raw.get("elapsed")
    events = raw.get("kernelEvents")
    if type(elapsed) is int and 0 <= elapsed <= 2**32 and isinstance(events, dict):
        result["kernelEvents"] = {k: events[k] for k in ("sleep","wake")
                                  if type(events.get(k)) is int and 0 <= events[k] <= elapsed}
    return {k:v for k,v in result.items() if v}


def _pair(current, before):
    # No machine identifier in the bundle. Require a matching configuration and plausible time line.
    for doc in (current, before):
        if (not isinstance(doc, dict) or type(doc.get("schema")) is not int or doc["schema"] != 1 or
                doc.get("intel") is not True or doc.get("host") != "Intel x86_64"):
            return "not-intel"
        facts = doc.get("macField")
        if not isinstance(facts, dict) or not all(facts.get(k) for k in ("cpu","gpus","darwin","osBuild")):
            return "incomplete"
        if not isinstance(facts["gpus"], list) or len(facts["gpus"]) > 32 or not all(isinstance(x,str) for x in facts["gpus"]):
            return "incomplete"
        if (not isinstance(facts["cpu"], str) or not re.fullmatch(r"i[3579]-[0-9]{4,5}[A-Z0-9]{0,2}", facts["cpu"])
                or not isinstance(facts["osBuild"], str) or not re.fullmatch(r"[0-9]{2}[A-Z][0-9]{1,5}[a-z]?", facts["osBuild"])):
            return "incomplete"
    a, b = current["macField"], before["macField"]
    if (current.get("osMajor") != before.get("osMajor") or
            any(a[k] != b[k] for k in ("cpu", "darwin", "osBuild")) or sorted(a["gpus"]) != sorted(b["gpus"])):
        return "different-configuration"
    try:
        t, s = (datetime.fromisoformat(d["checkedAt"].replace("Z", "+00:00")) for d in (current, before))
        if not t.tzinfo or not s.tzinfo or t <= s:
            return "time-order"
    except (AttributeError, KeyError, TypeError, ValueError, OverflowError):
        return "time-order"
    if not all(type(d.get("elapsed")) is int and 0 <= d["elapsed"] <= 2**32 for d in (a,b)):
        return "no-continuous-time"
    if a["elapsed"] <= b["elapsed"] or abs(a["elapsed"] - b["elapsed"] - (t-s).total_seconds()) > 10:
        return "boot-or-clock-changed"
    return "comparable"


def _changes(now, old):
    return {key: {"before":old[key], "after":now[key]} for key in sorted(now.keys() & old.keys())
            if now[key] != old[key] and "unknown" not in (now[key], old[key])}


def _usb(data, changes, audits):
    evidence = [f"{title} {data[key]}" for key,title in USB.items() if key in data]
    for key, delta in changes.items():
        evidence.append(f"{USB[key]} {delta['before']} → {delta['after']}")
    for row in audits:
        mapping = row.get("usbMap")
        if not mapping:
            continue
        mode = mapping["mode"]
        prefix = "Darwin " + row["darwin"] + " 副本"
        if mapping.get("basis") == "config":
            prefix = "Darwin " + row["darwin"] + " 模板配置"
        if mode == "explicit":
            evidence.append(f"{prefix}声明 {mapping['ports']} 个端口，单控制器最多 {mapping['maxPortsPerController']} 个。")
        elif mode == "default":
            action = "声明" if mapping.get("basis") == "config" else "使用"
            evidence.append(prefix + action + "通用默认匹配，缺少逐端口定义。")
        else:
            evidence.append(prefix + "未确认独立端口映射。")
        if mapping["review"]:
            evidence.append("待查 " + "、".join(mapping["review"]))
    if "usbHIDInterfaces" in changes:
        first = "HID 接口数变化。核对刚接入或拔下的键鼠与实际输入，先在同一插口复测。"
    elif "usbDevices" in changes:
        first = "USB 枚举数量变化。核对同一次操作是否连带 Hub 或其他设备，先用同一线材和端口复测。"
    else:
        first = "保留现有键鼠，选一个空闲端口，用已知可用的非存储外设做连接前后对照。"
    return dict(evidence=evidence, first=first,
                stop="若键鼠或已挂载磁盘失联，停止拔插和引导改动，保留可用控制方式。",
                rollback="移除本次新增的测试外设，恢复原接线。先保留已验证的映射副本。",
                verify="核对插入、拔出后计数和实际功能。逻辑端口数不能代替物理口数，HID 数不代表键鼠台数。")


def _audio(data, changes):
    out, inp = (data.get(k, "unknown") for k in ("defaultOutput", "defaultInput"))
    transport = data.get("outputTransport","unknown")
    evidence = [f"默认输出 {ROUTE[out]} · {TRANSPORT[transport]}", "默认输入 " + ROUTE[inp]]
    if "liveOutputs" in data:
        evidence.append(f"存活输出 {data['liveOutputs']}")
    if "outputTransport" in changes:
        evidence.append("先前输出 " + TRANSPORT[changes["outputTransport"]["before"]])
    for k,label in (("inputs","输入设备"),("outputs","输出设备"),("liveOutputs","存活输出"),("devices","音频设备总数")):
        if k in changes:
            evidence.append(f"{label} {changes[k]['before']} → {changes[k]['after']}")
    if data.get("devices") == 0:
        first = "当前环境未枚举到音频设备。先在本机登录桌面核对声音面板，排除会话或访问范围影响。"
    elif out in ("offline", "none", "noStream"):
        first = "先在声音面板核对默认输出和存活设备，再检查对应接线与驱动。"
    elif "inputs" in changes or "outputs" in changes:
        first = "默认路由和设备总数分开核对。保留接线，待系统重新枚举后再取报告。核对物理输入电平，先不重启音频服务。"
    elif transport in ("displayPort","hdmi"):
        first = "声音正在走显示器链路。核对屏幕是否有扬声器、屏幕静音及系统所选输出。"
    elif inp in ("offline","none","noStream"):
        first = "先核对默认输入的麦克风与输入电平，单独确认使用方的录音授权。"
    else:
        first = "核对当前输出、静音和端口。将板载、USB、蓝牙与显示器音频分开验证。"
    return dict(evidence=evidence, first=first,
                stop="未获同意不录音或改变默认输出。设备列表为空时先核实本机环境，不据此换驱动。",
                rollback="如手动切换过路由，恢复原输入、输出、音量和接线。",
                verify="只读检查仅确认路由。听音与录音回放需要分别确认。")


def _radio(data, bluetooth):
    wifi = data.get("wifi", "unknown")
    awdl = data.get("awdl", "unknown")
    network = data.get("network", "unknown")
    evidence = ["普通网络接口 " + LINK[network], "Wi-Fi 电源 " + POWER[wifi], "AWDL " + LINK[awdl],
                "蓝牙控制器可见" if data.get("bluetooth") == "present" else "蓝牙控制器状态未知"]
    if bluetooth:
        first = "核对蓝牙开关与目标外设的回连。控制器不可见时先对照内部 USB 端口与固件驱动。"
    elif wifi == "off":
        first = "先核对 Wi-Fi 开关。其他接口运行时仍可能通过有线联网。"
    elif awdl in ("down","absent","up") and network == "running":
        first = "普通接口运行，AWDL 尚未就绪。分别核对无线驱动、蓝牙和隔空投送接收范围。"
    else:
        first = "分别确认普通网络、Wi-Fi 电源、蓝牙控制器与隔空投送接收范围。"
    return dict(evidence=evidence, first=first,
                stop="保留当前远程连接，不自动关网、删除配对或清除网络偏好。",
                rollback="恢复原接收范围和原无线开关状态，保留已配对设备。",
                verify="用原外设确认重连，再由同一对端双向发现与收发。接口标志不能证明实际传输成功。")


PAIR_LABEL = {
    "not-intel": "缺少两份原生 Intel 报告。",
    "incomplete": "缺少 CPU、显卡、系统构建或内核记录。",
    "different-configuration": "前后硬件或系统记录不一致。",
    "time-order": "报告时间缺失或顺序不对。",
    "no-continuous-time": "缺少连续运行计时，请用 138 及以上版本重新采集。",
    "boot-or-clock-changed": "可能已重启或校时，跳过前后变化判读。",
    "comparable": "配置和计时可对照，请确认两份报告来自同一台机器。",
}


def _drivers(checks, changes, loaded):
    notes = [f"{name} {item['before']} → {item['after']}" for name,item in changes.items()]
    notes.extend(f"本机加载 {name} {loaded[name]}" for name in sorted(loaded) if name not in changes)
    if not checks:
        notes.append("没有可比的 EFI 副本，无法核实加载版本与副本是否一致。")
    for check in checks:
        versions = check.get("versions", {})
        for entry in versions.get("different", []):
            notes.append(f"{entry['name']} 副本 {entry['copy']}，本机 {entry['runtime']}")
        match = check.get("comparison") or {}
        for key,label in (("copyOnly","仅副本选中"), ("runtimeOnly","仅本机加载")):
            if match.get(key):
                notes.append(label + " " + "、".join(match[key]))
    return dict(evidence=notes, first="检查副本日期、目标内核及完整扩展标识，先找出更新前后唯一变化。",
                stop="副本缺件、版本来源不明或两套图形插件冲突时停止替换，不直接部署模板。",
                rollback="保留可启动原件和当前副本，按依赖关系核对同一套已知可用版本。",
                verify="核对已选和已加载的版本及实际功能。版本相同不能证明文件相同或确认启动来源。")


def _recheck(report, later, pair):
    status = _pair(later, report) if pair["status"] == "comparable" else pair["status"]
    result = dict(status=status, reason=PAIR_LABEL[status], changes={})
    if status != "comparable":
        return result
    # Compare only changes that were actually visible in the first two snapshots.
    last = _facts(later)
    for section, fields in pair["changes"].items():
        if section == "sleep":
            continue
        for key, delta in fields.items():
            value = last.get(section, {}).get(key)
            if value in (None, "unknown"):
                state = "unknown"
            elif value == delta["before"]:
                state = "returned"
            elif value == delta["after"]:
                state = "unchanged"
            else:
                state = "changed-again"
            result["changes"].setdefault(section, {})[key] = dict(state=state, value=value)
    return result


def triage(report, before, diagnostic, chosen, stage, later=None):
    # 'chosen' retains the user's order. Only append observations that need attention.
    now = _facts(report)
    old, changes, result, details = {}, {}, {}, {}
    checks = diagnostic.get("efi", {}).get("checks", [])
    if before is not None:
        pair = _pair(report, before)
        if diagnostic.get("kernelConflict"):
            pair = "different-configuration"
        if pair == "comparable":
            old = _facts(before)
            for section in sorted((now.keys() & old.keys()) - {"kernelEvents"}):
                delta = _changes(now[section], old[section])
                if delta:
                    changes[section] = delta
        result["pair"] = dict(status=pair, reason=PAIR_LABEL[pair], changes=changes)
        if later is not None:
            result["recheck"] = _recheck(report, later, result["pair"])
    if now:
        result["observations"] = now
    if stage is not None and "boot" not in chosen:
        chosen.insert(0, "boot")
    usb, audio, radio = (now.get(k, {}) for k in ("usb","audio","radio"))
    map_issues = {code for row in checks for code in row.get("usbMap", {}).get("review", [])}
    driver_drift = any(row.get("versions", {}).get("different") or
                       any((row.get("comparison") or {}).get(k) for k in ("runtimeOnly","copyOnly"))
                       for row in checks)
    for key, active in (
        ("usb", "usb" in changes or map_issues - {"usb-map-unverified"}),
        ("flicker", "panel" in changes),
        ("audio", "audio" in changes or audio.get("defaultOutput") in ("none", "offline", "noStream")
         or audio.get("defaultInput") in ("offline","noStream")),
        ("wireless", "radio" in changes or radio.get("awdl") in ("absent","up","down")),
        ("bluetooth", "bluetooth" in changes.get("audio", {}).get("outputTransport", {}).values()),
        ("wake", "sleep" in changes),
        ("drivers", "versions" in changes or driver_drift or
         (diagnostic.get("templateMissing") and now.get("versions"))),
    ):
        if active and key not in chosen:
            chosen.append(key)
    for key in chosen:
        if key == "boot":
            details[key] = macfield_boot.decide(stage, diagnostic.get("efi"))
        elif key == "flicker":
            details[key] = macfield_flicker.decide(now.get("panel"), old.get("panel"), protected="stop" in chosen)
            details[key]["title"] = "内屏模式对照与闪烁排查"
        elif key == "usb":
            details[key] = _usb(usb, changes.get("usb",{}), checks)
        elif key == "audio":
            details[key] = _audio(audio, changes.get("audio",{}))
        elif key in ("wireless","bluetooth"):
            details[key] = _radio(radio, key == "bluetooth")
        elif key == "drivers":
            details[key] = _drivers(checks, changes.get("versions",{}), now.get("versions",{}))
        elif key == "wake":
            case = diagnostic.get("hardware", {})
            details[key] = macfield_wake.decide(now, old,
                                                case=case.get("id") if case.get("confidence") == "exact" else None,
                                                protected="stop" in chosen,
                                                start=before["macField"]["elapsed"] if old else None)
    for section, fields in result.get("recheck", {}).get("changes", {}).items():
        key = {"versions": "drivers", "radio": "wireless", "panel": "flicker"}.get(section, section)
        if key not in details:
            continue
        restored = sum(d["state"] == "returned" for d in fields.values())
        details[key]["evidence"].append(f"复测时 {restored}/{len(fields)} 个变化字段回到原值。")
        if restored == len(fields) and section != "panel":
            details[key]["first"] = "变化字段已恢复，保留配置，复核实际功能和接线。相同计数不能证明是同一设备。"
    return result, details
