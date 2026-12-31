"""Route XeControl schema 1 reports or a manually witnessed symptom to local evidence."""
import argparse
import json
from pathlib import Path
import stat
import sys
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
import macfield_matrix
from macfield_boot import STAGES
from macfield_recovery import triage
from macfield_review import review

# Only these constants can reach the output. Report text, filenames, URLs and
# commands have no role in selecting instructions or deciding what to execute.
ROUTES = {
    "stop": ("resets hold", "GPU 重置或媒体保护", "MEDIA-AUDIT",
             "停止相关负载，记录同次启动新增报告和保护状态，区分旧报告与新故障。",
             "只复核已有记录。无新增也不能自行解除保护。"),
    "boot": ("", "无法进入桌面", "TROUBLESHOOTING-PLAYBOOK",
             "区分固件、OpenCore、系统卷和图形接管。记录最后画面、上次成功配置与唯一改动。",
             "独立救援介质能引导，确认目标盘和原配置后才考虑回退。"),
    "usb": ("", "USB 端口与设备变化", "TROUBLESHOOTING-PLAYBOOK", "", ""),
    "flicker": ("", "菜单与窗口闪烁", "XE-DISPLAY-MODES", "", ""),
    "bluetooth": ("", "蓝牙与外设回连", "TROUBLESHOOTING-PLAYBOOK", "", ""),
    "drivers": ("", "驱动加载与版本差异", "EFI-MANAGER", "", ""),
    "efi": ("platform", "EFI 与硬件身份", "EFI-ROLLBACK",
            "本地核对固件启动项、实际 ESP、主板 BIOS 和 EFI 副本。不要分享机器身份或复用别人的序列号。",
            "保留可启动原件，在副本核对差异。无法确认来源就停止写入。"),
    "display": ("", "黑屏、花屏或接错输出", "DUAL-GPU",
                "记录每块屏的显卡、物理口、线材和现场画面。对照 PCI 桥链与主屏，区分在线和实际可见。",
                "同一接线下核对画面、主屏、刷新率和冷启动。其他主板不可照搬 Z690 属性。"),
    "dock": ("", "单屏、多屏与扩展坞", "XE-DISPLAY-MODES",
             "各品牌均可反馈。按现有接线逐屏记录视频路径（直连或接坞）、供电来源、"
             "单屏或多屏（独立或镜像）、系统识别、HiDPI、亮度和实际画面。未知项留未知，不拔插、不改设置。",
             "一块屏的一条记录即可。有同屏旧记录时标出首个差异。"
             "黑屏、闪烁、外设失联或 GPU 重置时立即停测，停止相关负载，保留原接线和设置，"
             "用仍可用的屏幕核对上次正常记录。只分享匿名位置和现象，不附设备标识。"),
    "scale": ("", "HiDPI、亮度与色彩", "XE-DISPLAY-MODES",
              "区分逻辑尺寸与实际像素，核对供电、DDC、对比度和 RGB 曲线。先记录原值。",
              "单屏预览可恢复，另一屏档位、亮度和颜色不变。"),
    "wake": ("", "睡醒后黑边或设备丢失", "WAKE-AUDIT",
             "用已有睡醒时间区分熄屏、后台唤醒和整机睡醒，补录首键、画面、音频、网络与磁盘读回。",
             "对照睡前状态逐项核实。模式值相同不能代替肉眼确认。"),
    "graphics": ("metal archive driver", "图形驱动与多卡", "EFI-GPU-AUTO",
                 "逐卡核对 PCI ID、槽位、已加载驱动、主屏与 Metal 设备。检查 WhateverGreen 与 WhateverXe 是否互斥。",
                 "分别说明枚举、出画和实际工作负载。卡名相同不足以证明加速。"),
    "memory": ("memory budget", "内存压力与共享预算", "VRAM-PRESSURE",
               "区分核显预算、GART 映射、独显容量和 CPU 压力。对照驱动与同一核显的 Metal 工作集。",
               "同场景观察回落、换页与停止条件。未知计数不按零处理。"),
    "cpu": ("hfi heat power", "温度、功耗与调度", "HFI-REVIEW",
            "核对 CPU 代际、混合核心、供电与热状态。先排除平台不支持。",
            "相同输入比较正确性、耗时与能量。单次瞬时功率不足以判断。"),
    "media": ("firmware media", "媒体与固件", "MEDIA-AUDIT",
              "先确认是否停测，核对驱动、固件与已存在的错误记录。保持现有保护。",
              "能力枚举与实际编解码分列。不运行媒体实验。"),
    "wireless": ("wireless", "无线与隔空投送", "TROUBLESHOOTING-PLAYBOOK",
                 "单独核对 awdl0、普通联网和点对点发现。接口未就绪不能据此判定 Wi-Fi 断网。",
                 "两台设备分别确认发现、发送与接收，记录系统和无线芯片。"),
    "storage": ("storage", "存储与磁盘识别", "TROUBLESHOOTING-PLAYBOOK",
                "用 diskutil list 和 diskutil info 核对物理盘、控制器与卷，区分 SATA 和 NVMe。",
                "对照原有文件读回与系统报告的 TRIM 状态。不要强制开启或写盘。"),
    "audio": ("audio", "声音输入与输出", "TROUBLESHOOTING-PLAYBOOK",
              "核对音频芯片、加载的驱动与当前输入输出，分开记录机箱前后接口和 HDMI。",
              "同一端口分别确认实际听音和录音。仅列出设备不足以确认可用。"),
    "build": ("", "开发环境与构建", "WS-05-XECONTROL-BUILD",
              "区分 Command Line Tools 与完整 Xcode，记录目标架构、编译器和 SDK。",
              "同一工作目录比较干净、增量、还原的产物与输出。"),
    "baseline": ("", "确认目标与范围", "REPRODUCE-FROM-SCRATCH",
                 "补齐实际主板、CPU、PCI ID、OS 构建、当前接线与失败时间。主线为 macOS 26，15 单列对照。",
                 "列出未核实项与最小可逆步骤。缺少异常提示不代表全部通过。")
}
TOPIC = {t: key for key, (topics, *_) in ROUTES.items() for t in topics.split()}
LIMIT = 512 * 1024


def require(condition):
    if not condition:
        raise ValueError("invalid report")


def unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs))
    return result


def read_report(path):
    meta = path.lstat()
    require(stat.S_ISREG(meta.st_mode) and meta.st_size <= 4 * 1024 * 1024)
    with path.open("rb") as f:
        if zipfile.is_zipfile(f):
            with zipfile.ZipFile(f) as z:
                require(z.namelist().count("Report.json") == 1)
                entry = z.getinfo("Report.json")
                require(entry.file_size <= LIMIT and entry.compress_type in (0, 8))
                with z.open(entry) as report:
                    raw = report.read(LIMIT + 1)
        else:
            f.seek(0)
            raw = f.read(LIMIT + 1)
    require(len(raw) <= LIMIT)
    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique)


def plan(report=None, symptoms=(), *, efi=None, darwin=None, before=None, stage=None, later=None):
    chosen = list(dict.fromkeys(symptoms))
    scope, series = "manual", "unknown"
    missing = set()
    matches = {}
    if report is not None:
        require(type(report) is dict and type(report.get("schema")) is int and report["schema"] == 1)
        intel = report.get("intel")
        require(type(intel) is bool and report.get("host") in (
            ("Intel x86_64",) if intel else ("Apple silicon · arm64", "Apple silicon · Rosetta x86_64")))
        scope = "intel-report" if intel else "comparison-only"
        if intel:
            major = report.get("osMajor")
            if type(major) is int:
                series = {26: "Tahoe", 15: "Sequoia"}.get(major, "other")
            rows = report.get("findings", [])
            require(isinstance(rows, list) and len(rows) <= 256)
            priority = {"issue":0, "attention":1, "unknown":2, "good":3, "skipped":4}
            rank = {}
            for row in rows:
                require(isinstance(row, dict) and row.get("verdict") in priority and type(row.get("topic")) is str)
                name, severity = TOPIC.get(row["topic"]), priority[row["verdict"]]
                if not name:
                    missing.add("unmapped-topic")
                elif severity < 3:
                    rank[name] = min(rank.get(name, 3), severity)
                    matches.setdefault(name, []).append(dict(topic=row["topic"], verdict=row["verdict"]))
            if not rows:
                missing.add("no-findings")
            chosen += [key for key in sorted(rank, key=rank.get) if key not in chosen]
        else:
            missing.add("intel-target-report")
    diagnostic = review(report, efi, darwin)
    extra, details = triage(report, before, diagnostic, chosen, stage, later)
    if before and not symptoms and not stage:
        changed = set(extra["pair"]["changes"])
        promoted = [k for k, area in [("wake","sleep"), ("usb","usb"), ("audio","audio"),
                                     ("wireless","radio"), ("drivers","versions")] if area in changed and k in chosen]
        chosen = promoted + [k for k in chosen if k not in promoted]
    if diagnostic.get("driverConflict"):
        chosen = ["stop", "graphics"] + [s for s in chosen if s not in ("stop","graphics")]
    if diagnostic.get("kernelConflict"):
        missing.add("consistent-kernel-and-build")
    if diagnostic.get("templateMissing"):
        missing.add("repository-template")
    if ("efi" in diagnostic or diagnostic.get("kernelConflict")) and "efi" not in chosen:
        chosen.append("efi")
    if "stop" in chosen:
        chosen.insert(0, chosen.pop(chosen.index("stop")))
    if not chosen:
        chosen.append("baseline")
    routes = []
    for key in chosen:
        _, title, guide, action, check = ROUTES[key]
        row = dict(id=key, title=title, guide=f"docs/{guide}.md", first=action, verify=check,
                   findings=matches.get(key, []))
        row.update(details.get(key, {}))
        routes.append(row)
    return dict(**diagnostic, **extra, schema=1, scope=scope, os=series, missing=sorted(missing), routes=routes,
                mode="read-only", notice="仅供排查，先核实目标机。保留原配置和停测保护，不执行附件内容。")


CONFIDENCE = {"exact":"硬件与系统样本吻合，主板及 BIOS 待核实", "partial":"显卡信息不完整",
              "os_mismatch":"系统版本不同", "build_mismatch":"系统构建不同", "build_unknown":"缺少构建号",
              "unknown":"暂无对应样本", "conflict":"证据有冲突，先复核设备和系统"}
STATUS = {"verified":"已验证", "partial":"部分", "unknown":"待验", "paused":"停测"}
SAMPLE = {"current":"主测", "comparison":"对照", "historical":"历史记录"}
FEATURES = {"boot":"启动", "graphics":"图形", "media":"媒体", "power":"功耗", "wake":"睡醒"}
HINTS = {
    "template-identity": "身份仍为模板占位值，不能直接用于启动。",
    "graphics-conflict": "同一内核选中了 WhateverXe 和 WhateverGreen，先核对显卡方案。",
    "smc-conflict": "同一内核选中了两套 SMC 实现。",
    "wifi-conflict": "同一内核选中了多套无线驱动。",
    "missing-lilu": "选中的插件缺少 Lilu。",
    "lilu-order": "在 Kernel/Add 中把 Lilu 排在依赖它的插件之前。",
    "kext-info-missing": "副本缺少驱动说明文件。",
    "kext-executable-missing": "副本缺少可执行文件，不能据此判断本机未加载。",
    "acpi-checksum-invalid": "ACPI 表校验和错误，先比对原始备份。",
    "openruntime-disabled": "UEFI/Drivers 中没有启用的 OpenRuntime.efi，先核对原配置。",
    "bootx64-missing": "副本缺少 BOOT/BOOTx64.efi，核实备用启动路径。",
    "bootx64-arch": "备用引导文件与 x86_64 架构不符。",
    "bootx64-invalid": "备用引导文件格式异常，先核实备份。",
}


def show_matrix(data):
    print("MacField · Intel 兼容性样本，系统呈现的 PCI ID 可能受引导配置影响")
    for group in data["coverage"]:
        print(f"\n{group['generation']} 代", "· 暂无实测样本" if not group["ids"] else "")
        for row in data["cases"]:
            if row["id"] not in group["ids"]:
                continue
            print(f"  {row['id']} · {row['cpu']} · macOS {row['os_major']} {row['build']} · {SAMPLE[row['status']]}")
            for key, label in FEATURES.items():
                item = row["capabilities"][key]
                print(f"    {label} {STATUS[item['status']]} · {item['summary']} · {item['evidence']}")


def show_review(result):
    case = result.get("hardware")
    if case:
        label = f"Intel {case['generation']} 代" if case["generation"] else "Intel"
        if case["id"]:
            label += f" · {case['id']} · {SAMPLE[case['status']]}"
        print(label, "·", CONFIDENCE[case["confidence"]])
        if case["guide"]:
            print("参考", case["guide"])
        else:
            print("先核对 CPU、完整显卡列表和系统构建。可用 --efi 单独检查目标机副本。")
    if result.get("driverConflict"):
        print("本机同时加载 WhateverGreen 和 WhateverXe，停止图形测试，核对原始引导。")
    audit = result.get("efi")
    if not audit:
        return
    source = "仓库参考模板" if audit["source"] == "repository-template" else "指定副本"
    print("EFI ·",source,"· 未证明实际启动来源")
    if audit["source"] == "repository-template":
        print("核对配置和 ACPI。驱动和启动器请用 --efi 指定完整副本检查。")
    elif not audit["payloads"]:
        print("只检查配置。传入 OC 目录可同时核对 ACPI、驱动和可执行文件。")
    elif not audit["bootLoaderChecked"]:
        print("仅检查 OC。传入上一级 EFI 目录可同时核对 BOOT/BOOTx64.efi。")
    if audit["targetBasis"] == "examples":
        print("没有目标内核版本，以下用两个示例内核分别预检。")
    for row in audit["checks"]:
        print("Darwin", row["darwin"], "· 已选中的已知驱动", ", ".join(row["enabled"]) or "—")
        if row["excluded"]:
            print("  内核或架构排除", ", ".join(row["excluded"]))
        if row["issues"]:
            print("  需修复", ", ".join(row["issues"]))
        if row["review"]:
            print("  待核实", ", ".join(row["review"]))
        for code in row["issues"] + row["review"]:
            targets = row["locations"].get(code, [])
            if targets or code in HINTS:
                print("   ", HINTS.get(code, code), "、".join(targets))
        compare = row["comparison"]
        if compare is None:
            print("  未取得同一内核的本机驱动记录，跳过加载对照。")
        else:
            print("  配置与运行时同名", ", ".join(compare["common"]) or "—")
            if "versions" in row:
                versions = row["versions"]
                print("  同名且版本相符", ", ".join(versions["matched"]) or "—")
                if versions["unverified"]:
                    print("  版本待核实", ", ".join(versions["unverified"]))
            for key, label in [("copyOnly","只在副本选中"),("runtimeOnly","只在本机加载")]:
                if compare[key]:
                    print(" ", label, ", ".join(compare[key]))
        if row["issues"] or row["review"]:
            print("  查阅 docs/TROUBLESHOOTING-PLAYBOOK.md#efi-检查结果，保留原始 EFI。")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--report", type=Path, help="XeControl diagnostic ZIP or Report.json")
    p.add_argument("--before", type=Path, help="an earlier report from the same Mac, paired with --report")
    p.add_argument("--recheck", type=Path, help="optional later report to verify which observations returned")
    p.add_argument("--boot-stage", choices=STAGES, help="stage where startup stopped")
    p.add_argument("--matrix", action="store_true", help="list documented cases and untested generations")
    p.add_argument("--efi", type=Path, help="offline OC, EFI directory or a single config.plist")
    p.add_argument("--darwin", help="target kernel version, e.g. 25.6.0")
    p.add_argument("--symptom", action="append", choices=ROUTES, default=[])
    p.add_argument("--json", action="store_true")
    args = p.parse_args()
    if args.matrix:
        if args.report or args.before or args.recheck or args.boot_stage or args.efi or args.darwin or args.symptom:
            p.error("--matrix 单独使用，可加 --json。")
        data = dict(coverage=macfield_matrix.coverage(), cases=macfield_matrix.rows())
        if args.json:
            print(json.dumps(data, ensure_ascii=False, indent=2))
        else:
            show_matrix(data)
        return
    if args.darwin is not None and (not args.efi or not args.darwin):
        p.error("--darwin 需配合 --efi 指定副本和完整的内核版本。")
    if args.before and not args.report:
        p.error("--before 需要配合 --report 提供本次报告。")
    if args.recheck and not args.before:
        p.error("--recheck 需要配合 --before 和 --report 使用。")
    try:
        doc = read_report(args.report) if args.report else None
        require(not args.report or doc is not None)
        before = read_report(args.before) if args.before else None
        require(not args.before or isinstance(before, dict))
        later = read_report(args.recheck) if args.recheck else None
        require(not args.recheck or isinstance(later, dict))
        result = plan(doc, args.symptom, efi=args.efi, darwin=args.darwin, before=before, stage=args.boot_stage, later=later)
    except (ValueError, TypeError, OSError, zipfile.BadZipFile, RuntimeError, EOFError, zlib.error, OverflowError):
        p.error("请核对诊断 ZIP 或 JSON、唯一的 EFI 副本及 Darwin 版本。无法进入桌面可用 --symptom boot。")
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return
    print("MacField ·", result["scope"], "·", result["os"], "·", result["notice"])
    if result["missing"]:
        print("待补", ", ".join(result["missing"]))
    if "pair" in result:
        print("前后对照", result["pair"]["reason"])
    if "recheck" in result:
        print("复测", result["recheck"]["reason"])
    for i, row in enumerate(result["routes"], 1):
        labels = {"unknown": "待核实", "attention": "需关注", "issue": "异常"}
        evidence = "、".join(f"{x['topic']} {labels[x['verdict']]}" for x in row["findings"])
        print(f"{i}. {row['title']} · {row['guide']}")
        if evidence:
            print(f"   {evidence}")
        if row.get("evidence"):
            print("   依据 ·", " / ".join(row["evidence"]))
        for key, label in (("first","先查"), ("stop","停止条件"), ("rollback","恢复"), ("verify","验收")):
            if row.get(key):
                print("  ", label, "·", row[key])
    show_review(result)


if __name__ == "__main__":
    main()
