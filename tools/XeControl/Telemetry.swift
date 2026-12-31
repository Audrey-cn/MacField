import Foundation
import IOKit
import Darwin
import CoreWLAN

enum MacFieldRadio {
    static func snapshot() -> [String: String] {
        var result = ["network": "unknown", "awdl": "unknown", "wifi": "unknown", "bluetooth": "unknown"]
        // The app calls this from its detached checkup. The command-line tool runs synchronously.
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let list {
            defer { freeifaddrs(list) }
            var ordinary: [UInt32] = []
            var awdl: [UInt32] = []
            var current: UnsafeMutablePointer<ifaddrs>? = list
            while let entry = current {
                let interface = entry.pointee
                current = interface.ifa_next
                let name = String(cString: interface.ifa_name)
                if name == "awdl0" {
                    awdl.append(interface.ifa_flags)
                } else if name.hasPrefix("en"), !name.dropFirst(2).isEmpty,
                          name.dropFirst(2).allSatisfy({ $0.isNumber }) {
                    ordinary.append(interface.ifa_flags)
                }
            }
            result["network"] = linkState(ordinary)
            result["awdl"] = linkState(awdl)
        }
        if let radios = CWWiFiClient.shared().interfaces(), !radios.isEmpty {
            result["wifi"] = radios.contains { $0.powerOn() } ? "on" : "off"
        }
        let controller = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOBluetoothHCIController"))
        if controller != 0 {
            IOObjectRelease(controller)
            result["bluetooth"] = "present"
        }
        return result
    }

    static func linkState(_ flags: [UInt32]) -> String {
        guard !flags.isEmpty else { return "absent" }
        let enabled = flags.filter { $0 & UInt32(IFF_UP) != 0 }
        if enabled.isEmpty { return "down" }
        return enabled.contains { $0 & UInt32(IFF_RUNNING) != 0 } ? "running" : "up"
    }
}

func tableReport(_ data: Data, caps: UInt32?, itd: Bool = false) -> String {
    guard data.count >= 16 else { return "HFI table incomplete (\(data.count) bytes)" }
    let timestamp = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
    let bytes = Array(data)
    let header = "HFI table timestamp \(timestamp)  perf_cap_changed \(bytes[8])  ee_cap_changed \(bytes[9])"
    let stride = itd ? 8 : 2
    let count = min(12, (bytes.count - 16) / stride)
    if caps == 3 && count > 0 {
        let scores = (0..<count).map { idx in
            "C\(idx)[\(bytes[16 + idx * stride]),\(bytes[17 + idx * stride])]"
        }
        let line1 = scores.prefix(6).joined(separator: " ")
        let line2 = scores.dropFirst(6).joined(separator: " ")
        return header + " (sample of \(count) entries)\n[perf,ee]  " + line1 + (line2.isEmpty ? "" : "\n           " + line2)
    }
    let raw = bytes.prefix(16).map { String(format: "%02X", $0) }
    return header + "\nHFI head  " + raw.joined(separator: " ")
}

func gpuProperties() -> [String: Any] {
    guard XeHost.current.isIntel else { return [:] }
    let keys = ["model", "XeHFISchedActive", "XeHFIEnabled", "XeHFICaps", "XeITDSupported", "XeHFIPtr",
                "XeHFIConfig", "XeHFITimestamp", "XeHFITableHead", "XeHFISchedStats", "XeHFISchedPCores", "XeHFISchedECores", "XePowerPL1W", "XePowerPL2W", "XePowerLocked", "XeHFISchedOffsetsAuto"]
    var values = [String: Any]()
    var iterator: io_iterator_t = 0
    if IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane,
                                IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS {
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var name = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(entry, &name) == KERN_SUCCESS else { continue }
            let service = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard service == "GPU" || service == "IGPU" else { continue }
            var candidate = [String: Any]()
            for key in keys {
                candidate[key] = IORegistryEntryCreateCFProperty(entry, key as CFString,
                    kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if candidate.count > values.count { values = candidate }
        }
    }
    return values
}

func gpuLabel(_ gpu: String?, properties: [String: Any]) -> String {
    guard let gpu else { return "—" }
    guard gpu.contains("TGL Unknown"), let bytes = properties["model"] as? Data,
          let label = String(data: bytes.prefix { $0 != 0 }, encoding: .utf8),
          label.hasPrefix("Intel") else { return gpu }
    return label
}

func hfiStatus(_ values: [String: Any] = gpuProperties()) -> String {
    guard XeHost.current.isIntel else { return "Scheduling managed by macOS" }
    func number(_ key: String) -> NSNumber? { values[key] as? NSNumber }
    func flag(_ key: String) -> String {
        number(key).map { $0.boolValue ? "Yes" : "No" } ?? "Unavailable"
    }
    func hex(_ key: String) -> String {
        number(key).map { String(format: "0x%016llX", $0.uint64Value) } ?? "Unavailable"
    }
    let caps = number("XeHFICaps")?.uint32Value
    let boot = sys("kern.bootargs")
    let args = arguments(boot)
    let switches = ["-wex-hfi", "-wex-hfi-enable"].map {
        "\($0)  \(boot == "Unavailable" ? boot : args.contains($0) ? "On" : "Off")"
    }
    return """
    \(switches.joined(separator: "  "))
    XeHFIEnabled \(flag("XeHFIEnabled"))  XeITDSupported \(flag("XeITDSupported"))
    XeHFISchedActive \(flag("XeHFISchedActive"))
    XeHFICaps \(caps.map { String(format: "0x%X", $0) } ?? "Unavailable")
    XeHFIPtr \(hex("XeHFIPtr"))  XeHFIConfig \(hex("XeHFIConfig"))
    XeHFITimestamp \(number("XeHFITimestamp")?.uint64Value.description ?? "Unavailable")
    \((values["XeHFITableHead"] as? Data).map { tableReport($0, caps: caps, itd: number("XeITDSupported")?.boolValue ?? false) } ?? "XeHFITableHead unavailable")
    """
}

func awdlState() -> String {
    var list: UnsafeMutablePointer<ifaddrs>?
    var state = "Unavailable"
    if getifaddrs(&list) == 0, let list {
        defer { freeifaddrs(list) }
        state = "Absent"
        var current: UnsafeMutablePointer<ifaddrs>? = list
        while let entry = current {
            let interface = entry.pointee
            current = interface.ifa_next
            guard String(cString: interface.ifa_name) == "awdl0" else { continue }
            let up = interface.ifa_flags & UInt32(IFF_UP) != 0
            let running = interface.ifa_flags & UInt32(IFF_RUNNING) != 0
            state = "\(up ? "UP" : "DOWN")  \(running ? "RUNNING" : "Stopped")"
            break
        }
    }
    return state
}

func airDropStatus(_ state: String = awdlState()) -> String {
    let mode = UserDefaults(suiteName: "com.apple.sharingd")?.string(forKey: "DiscoverableMode") ?? "Default/unknown"
    let readiness = state == "UP  RUNNING" ? (mode == "Off" ? "Discovery off" : "AWDL ready") : "AWDL unavailable"
    let summary = "AirDrop \(readiness)  DiscoverableMode \(mode)"
    guard XeHost.current.isIntel else { return "awdl0 \(state)\n\(summary)" }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/kmutil")
    task.arguments = ["showloaded", "--list-only"]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    var driver = "Unavailable"
    if (try? task.run()) != nil {
        let loaded = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        if task.terminationStatus == 0 {
            driver = loaded.localizedCaseInsensitiveContains("ForbiddenItlwm") ? "Loaded" : "Absent"
        }
    }
    return "awdl0 \(state)  ForbiddenItlwm \(driver)\n\(summary)"
}

func runTool(_ path: String, _ args: [String], requireSuccess: Bool = false) -> String {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardOutput = pipe
    task.standardError = pipe
    guard (try? task.run()) != nil else { return "Unavailable" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    if requireSuccess && task.terminationStatus != 0 { return "Unavailable" }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

// Resolve both a CLI checkout and an app beside the checkout without assuming a home folder.
func mediaSearchDirectories() -> [URL] {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let executable = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() ?? cwd
    let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
    let roots = [executable, bundleParent, cwd, cwd.appendingPathComponent("tools/XeControl")]
    return roots.flatMap { [$0, $0.appendingPathComponent("../VDBoxUnified").standardized,
                            $0.appendingPathComponent("VDBoxUnified")] }
        + [URL(fileURLWithPath: "/usr/local/lib"), URL(fileURLWithPath: "/usr/local/bin"),
           URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("bin")]
}

func mediaLibraryPath() -> String? {
    mediaSearchDirectories().map { $0.appendingPathComponent("libVDBox.dylib").path }
        .first { FileManager.default.isReadableFile(atPath: $0) }
}

func mediaExtensionStatus() -> String {
    guard XeHost.current.isIntel else { return "Media processing managed by macOS" }
    let backup = "/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsVADriver_orig"
    let boot = sys("kern.bootargs")
    let vp9 = arguments(boot).contains("-wex-vp9-vt")
    return """
    VP9 driver backup: \(FileManager.default.fileExists(atPath: backup) ? "Present (decode not tested)" : "Not found (decode not tested)")
    -wex-vp9-vt: \(vp9 ? "On" : boot == "Unavailable" ? "Unknown" : "Off") (boot configuration)
    Unified libVDBox.dylib: \(mediaLibraryPath() ?? "Not installed — build tools/VDBoxUnified or install in /usr/local/lib or ~/bin")
    """
}

func doctorReport() -> String {
    let platform = XeHost.current.label
    if !XeHost.current.isIntel {
        let (snapshot, checkup) = Checkup.capture(.systemDefault)
        return """
        \(platform) · macOS \(snapshot.version)
        \(checkup.summary)
        \(airDropStatus())
        """
    }
    let registry = runTool("/usr/bin/kmutil", ["showloaded", "--list-only"])
    let xe = registry.localizedCaseInsensitiveContains("WhateverXe")
    let green = registry.localizedCaseInsensitiveContains("WhateverGreen")
    let boot = sys("kern.bootargs")
    var lines = ["XeControl \(XeRelease.version) Doctor / 一键体检",
                 "Platform: \(platform) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                 "SIP: \(runTool("/usr/bin/csrutil", ["status"]))",
                 "WhateverXe loaded: \(xe ? "Detected" : "Not detected; verify Lilu + WhateverXe installation on Intel")"]
    if xe && green { lines.append("WARNING: WhateverGreen AND WhateverXe detected. Disable WhateverGreen in OpenCore config.plist before reboot; keep a rollback EFI.") }
    for flag in ["-wex-vram-auto", "-wex-hfi-sched"] {
        lines.append("\(flag): \(boot == "Unavailable" ? "Unknown" : arguments(boot).contains(flag) ? "On (configured; not proof of activation)" : "Off — review OpenCore boot-args for supported Intel hardware")")
    }
    lines.append("debug.xe_power_limit_w: \(kernelPowerLimitW().map { "\($0)W active" } ?? "Unavailable — kernel power control not active")")
    let fm = FileManager.default
    let restore = "/usr/local/bin/xe-metal3-restore"
    for name in ["AppleIntelTGLGraphicsMTLDriver", "AppleIntelTGLGraphicsVADriver"] {
        let bundle = "/Library/GPUBundles/\(name).bundle"
        guard fm.fileExists(atPath: bundle) else {
            lines.append("\(name): Not installed (expected on Apple Silicon)")
            continue
        }
        let target = "\(bundle)/Contents/MacOS/\(name)"
        let backup = target + "_orig"
        let hasBackup = fm.isReadableFile(atPath: backup)
        let hasRestore = fm.isExecutableFile(atPath: restore)
        let bundleBackup = fm.isReadableFile(atPath: bundle + ".orig/Contents/MacOS/" + name)
        let impostorBackup = fm.isReadableFile(atPath: bundle + "/Contents/MacOS/impostor_orig.dylib")
        if name.contains("MTL") {
            lines.append("Metal backup: bundle.orig \(bundleBackup ? "present" : "missing"); impostor_orig.dylib \(impostorBackup ? "present" : "missing")")
        }
        lines.append("\(name): \(fm.isReadableFile(atPath: target) ? "binary present" : "WARNING: binary missing"); _orig \(hasBackup ? "present" : "missing"); restore helper \(hasRestore ? "present" : "missing"). Integrity/signature not verified.")
        if name.contains("MTL"), hasRestore && bundleBackup {
            lines.append("Recovery if graphics fail: sudo /usr/local/bin/xe-metal3-restore (then reboot)")
        } else if hasBackup {
            lines.append("Recovery if graphics fail: sudo /bin/cp -p '\(backup)' '\(target)'")
            if name.contains("VA") {
                lines.append("Then: sudo /bin/rm -f '\(bundle)/Contents/MacOS/libVDBox.dylib'; sudo /usr/bin/killall VTDecoderXPCService")
            }
        } else {
            lines.append("WARNING: No verified recovery backup. Recover the original bundle from your trusted matching graphics installer/backup before changing it.")
        }
    }
    lines.append(mediaExtensionStatus())
    let player = mediaSearchDirectories().map { $0.appendingPathComponent("vdbox-play").path }
        .first { fm.isExecutableFile(atPath: $0) }
    lines.append("vdbox-play: \(player ?? "Not installed — build tools/VDBoxUnified and install vdbox-play in ~/bin or /usr/local/bin")")
    lines.append("Diagnostics are read-only; recovery commands above are manual.")
    return lines.joined(separator: "\n")
}

struct ContinuitySnapshot: Sendable {
    struct Item: Identifiable {
        let id, title, value, help: String
    }
    let awdl, discovery: String
    let advertising, receiving, airplay: Bool?
    let power: [String:Int]
    let log: String

    static func timers(_ raw: String) -> [String:Int] {
        var result = [String:Int]()
        for line in raw.split(separator:"\n") {
            let pieces = line.split(whereSeparator: { $0.isWhitespace })
            guard pieces.count >= 2, ["sleep","displaysleep","disksleep","standby","hibernatemode","powernap","tcpkeepalive","proximitywake"].contains(pieces[0]),
                  let n = Int(pieces[1]), n >= 0 else { continue }
            result[String(pieces[0])] = n
        }
        return result
    }

    static func capture() -> Self {
        let state = awdlState()
        let mode = UserDefaults(suiteName:"com.apple.sharingd")?.string(forKey:"DiscoverableMode") ?? "Default"
        let handoff = "com.apple.coreservices.useractivityd"
        let center = "com.apple.controlcenter"
        func flag(_ domain: String, _ key: String) -> Bool? {
            // Use the app preference search path, including host-specific overrides.
            guard let raw = CFPreferencesCopyAppValue(key as CFString, domain as CFString),
                  CFGetTypeID(raw) == CFBooleanGetTypeID() else { return nil }
            return raw as? Bool
        }
        let sending = flag(handoff,"ActivityAdvertisingAllowed")
        let receiving = flag(handoff,"ActivityReceivingAllowed")
        let play = flag(center,"AirplayRecieverEnabled") ?? flag(center,"AirPlayReceiverEnabled")
            ?? flag(center,"AirplayReceiverEnabled")
        let values = timers(runTool("/usr/bin/pmset",["-g"],requireSuccess:true))
        func show(_ v: Bool?) -> String { v.map { $0 ? "on" : "off" } ?? "default/unknown" }
        let pm = values.keys.sorted().map { "\($0) \(values[$0]!)" }.joined(separator:"\n")
        let log = """
        \(airDropStatus(state))
        Handoff advertising \(show(sending))  receiving \(show(receiving))
        AirPlay Receiver \(show(play))
        pmset -g · \(pm.isEmpty ? "unavailable" : "active settings")
        \(pm)
        """
        return Self(awdl:state, discovery:mode, advertising:sending, receiving:receiving,
                    airplay:play, power:values, log:log)
    }

    func rows(_ lang: Lang) -> [Item] {
        let t=lang.t
        let settings=t("查看系统设置","View in Settings")
        let ready=awdl=="UP  RUNNING"
        let off=discovery=="Off"
        let drop=off ? t("接收已关闭","Receiving off") : !ready ? settings :
            discovery=="Everyone" ? t("允许所有人发现","Everyone") :
            discovery=="Contacts Only" || discovery=="ContactsOnly" ? t("仅限联系人","Contacts only") : settings
        // Missing keys are common on a new Mac. A default preference is not
        // proof that another device is signed in or that a transfer works.
        let handoff: String = switch (advertising,receiving) {
        case (true,true): t("已开启","On")
        case (false,false): t("已关闭","Off")
        case (false,_): t("发送已关闭","Sending off")
        case (_,false): t("接收已关闭","Receiving off")
        case (nil,nil): t("系统默认","System default")
        default: settings
        }
        func timer(_ key:String) -> String {
            guard let n=power[key] else {return t("系统未提供计时","No timer reported")}
            return n==0 ? t("永不","Never") : t("闲置 \(n) 分钟后","After \(n) min idle")
        }
        return [
            Item(id:"drop",title:t("隔空投送","AirDrop"),value:drop,help:off || !ready ?
                t("先打开 Wi-Fi 和蓝牙，再到控制中心检查接收范围。","Turn on Wi-Fi and Bluetooth, then check visibility in Control Center.") :
                t("用附近设备试传一张照片。不使用时可改为仅限联系人。","Try sending a photo from a nearby device. Limit visibility to contacts when idle.")),
            Item(id:"handoff",title:t("接力","Handoff"),value:handoff,
                 help:t("在系统设置的「通用」中确认接力开关，两台设备需登录同一 Apple 账户。","Check Handoff under General. Use the same Apple Account on both devices.")),
            Item(id:"play",title:t("隔空播放接收器","AirPlay Receiver"),
                 value:airplay.map { $0 ? t("已开启","On") : t("已关闭","Off") } ?? settings,
                 help:airplay==true ? t("在同一网络的 iPhone 上打开屏幕镜像，查看能否找到本机。","Look for this Mac in Screen Mirroring on an iPhone on the same network.") :
                    t("要接收投屏，请在系统设置中搜索「隔空播放接收器」。","Search System Settings for AirPlay Receiver to accept streams.")),
            Item(id:"sleep",title:t("电脑自动睡眠","Computer sleep"),value:timer("sleep"),
                 help:power["sleep"]==0 ? t("闲置时电脑会保持唤醒。仍可从苹果菜单手动睡眠。","This Mac stays awake when idle. You can still choose Sleep in the Apple menu.") :
                    t("这是空闲计时设置。请手动睡眠并唤醒一次，确认设备恢复正常。","This is an idle timer. Test sleep and wake to check device recovery.")),
            Item(id:"display",title:t("自动关闭显示器","Display off"),value:timer("displaysleep"),
                 help:t("可在「系统设置 → 锁定屏幕」调整。关闭屏幕后电脑仍可继续工作。","Adjust under System Settings → Lock Screen. The Mac can keep working with the display off."))
        ]
    }
}

func continuityReport() -> String {
    let snapshot=ContinuitySnapshot.capture()
    let summary=snapshot.rows(.systemDefault).map { "\($0.title) · \($0.value)   \($0.help)" }.joined(separator:"\n")
    return summary + "\n\n" + snapshot.log
}
