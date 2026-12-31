import Foundation
import CoreGraphics
import IOKit
import CryptoKit
import Metal

#if !XE_PACKAGED
// Offline diagnostics and unit tests have no release pin. Never guess which optional CLI to launch.
enum PackageIdentity {
    static let ccs = "", cli = "", studio = ""
}
#endif

enum PackageFile {
    static func digest(_ url:URL) -> String? {
        guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, (1...32<<20).contains(size),
              let data = try? Data(contentsOf:url), data.count == size else { return nil }
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
}

enum CCSComponents: Equatable, Sendable {
    case missing, incomplete, mismatched, matched(URL)
    var executable:URL? { if case .matched(let url) = self { url } else { nil } }

    static func inspect(_ folders:[URL], cli:String, library:String) -> Self {
        let fm = FileManager.default
        var failure = Self.missing
        for directory in folders {
            let tool = directory.appendingPathComponent("xecontrol")
            let dylib = directory.appendingPathComponent("libXeCCSUnlock.dylib")
            guard fm.fileExists(atPath:tool.path) || fm.fileExists(atPath:dylib.path) else { continue }
            guard fm.isExecutableFile(atPath:tool.path), fm.isReadableFile(atPath:dylib.path) else {
                if failure == .missing { failure = .incomplete }
                continue
            }
            guard !cli.isEmpty, !library.isEmpty, PackageFile.digest(tool) == cli,
                  PackageFile.digest(dylib) == library else {
                failure = .mismatched
                continue
            }
            return .matched(tool)
        }
        return failure
    }
    static func current() -> Self {
        #if XE_GUI
        let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin")
        return inspect([bin,Bundle.main.bundleURL.deletingLastPathComponent()],
                       cli:PackageIdentity.cli, library:PackageIdentity.ccs)
        #else
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
              let digest = PackageFile.digest(executable) else { return .missing }
        return inspect([executable.deletingLastPathComponent()],cli:digest,library:PackageIdentity.ccs)
        #endif
    }
    func reason(_ l:Lang) -> String {
        switch self {
        case .missing: l.t("未安装按应用启动组件。","Per-app launch tools are missing.")
        case .incomplete: l.t("启动器和动态库未配齐或不可读取。","The launcher and library are incomplete or unreadable.")
        case .mismatched: l.t("组件与这份安装包不匹配。","The tools do not match this build.")
        case .matched: l.t("启动器和动态库与安装包一致。尚未验证压缩效果。","Launcher and library match this build. Compression is unverified.")
        }
    }
    static func setup(_ l:Lang) -> String {
        l.t("从同一份 Intel 安装包取出 xecontrol 和 libXeCCSUnlock.dylib，放在 App 旁或同一个 ~/bin 目录，再重新检测。",
            "Place xecontrol and libXeCCSUnlock.dylib from the same Intel package together beside the app or in ~/bin. Rescan.")
    }
}

enum StudioReadiness: Sendable {
    case missing, mismatch, noDevice, unreadable, capture, ready
    static let required:Set<String> = ["xeop_luma","xeop_horizontal","xeop_finish","xer_screen",
                                        "xer_wipe","xer_sculpture","xer_studio","xer_copper","xer_surface_id"]
    static func inspect(_ app:URL?, pin:String = PackageIdentity.studio) -> Self {
        guard let app else { return .missing }
        let url = app.appendingPathComponent("Contents/Resources/Studio.metallib")
        guard let sha = PackageFile.digest(url) else { return .missing }
        guard !pin.isEmpty, sha == pin else { return .mismatch }
        guard let device = MTLCreateSystemDefaultDevice() else { return .noDevice }
        guard let library = try? device.makeLibrary(URL:url), required.isSubset(of:library.functionNames) else { return .unreadable }
        if ProcessInfo.processInfo.environment["MTL_CAPTURE_ENABLED"] == "1" || MTLCaptureManager.shared().isCapturing {
            return .capture
        }
        return .ready
    }
    var state:CapabilityState {
        switch self {
        case .missing,.mismatch: .setup
        case .noDevice,.unreadable,.capture: .check
        case .ready: .available
        }
    }
    func evidence(_ l:Lang) -> String {
        switch self {
        case .missing: l.t("没有找到完整的图片工作台资源。","Image Studio resources were not found.")
        case .mismatch: l.t("图像库与这份安装包不匹配。","The image library does not match this build.")
        case .noDevice: l.t("系统没有提供默认 Metal 设备。","The system did not provide a default Metal device.")
        case .unreadable: l.t("当前 Metal 设备无法载入完整图像库。","The current Metal device cannot load the full image library.")
        case .capture: l.t("检测到 Metal 捕获设置，编译器可能拒绝处理。","Metal capture detected. The compiler may reject this workload.")
        case .ready: l.t("默认 Metal 设备已载入图像库，九个函数均存在。还未运行图片任务。","The default Metal device loaded all nine library functions. No image task was run during this scan.")
        }
    }
    func next(_ l:Lang) -> String {
        switch self {
        case .missing,.mismatch: l.t("请从同一安装包恢复完整的 XeControl.app，再重新检测。","Restore the complete XeControl.app from the same package and rescan.")
        case .noDevice,.unreadable: l.t("先核对系统版本与显卡驱动。保留原图，重新检测后再处理。","Check the OS and graphics driver. Keep the original image and rescan.")
        case .capture: l.t("如无需捕获，请在普通环境重新打开应用，再用内置场景验证。","When capture is no longer needed, reopen normally and verify with the built-in scene.")
        case .ready: l.t("图像处理库可用。仅检查函数是否齐全，未执行渲染。","All required functions were found. No rendering was performed.")
        }
    }
}


// Keep the marker independent of the report scan. A missing history remains
// unknown even if the hold is present. Rendering or changing language does no I/O.
struct MediaReportScan: Sendable {
    var history: GPUHistory?
    private(set) var heldWhenUnreadable = false

    static func capture(_ history: GPUHistory? = GPUHistory.read(),
                        fallbackHold: () -> Bool = { GPUHistory.hasHold() }) -> Self {
        Self(history:history, heldWhenUnreadable:history == nil && fallbackHold())
    }

    func notice(_ gate: MediaGate, _ l: Lang) -> String {
        if gate == .scanning || gate == .ready { return gate.notice(l) }
        if let history, history.hold || history.day > 0 {
            let details = history.recentSummary(l) + " " + history.recovery(l)
            return gate == .hold || gate == .recentReset ? details : gate.notice(l) + " " + details
        }
        if history == nil && heldWhenUnreadable {
            let reason = MediaGate.noReports.notice(l) + " " + GPUHistory.holdAdvice(l)
            return gate == .noReports ? reason : gate.notice(l) + " " + reason
        }
        return gate.notice(l)
    }
}

enum MediaGate: Equatable {
    case unsupported, scanning, timeout, hold, recentReset, noReports, firmware, incomplete, ready

    var testsPaused:Bool {
        self == .hold || self == .recentReset || self == .timeout || self == .noReports
    }

    static func evaluate(supported: Bool, scanned: Bool, timedOut: Bool,
                         resets: GPUHistory?, firmware: Bool?, helpers: Bool = true) -> Self {
        guard supported else { return .unsupported }
        guard scanned else { return .scanning }
        guard !timedOut else { return .timeout }
        guard let resets else { return .noReports }
        guard !resets.hold else { return .hold }
        guard resets.day == 0 else { return .recentReset }
        guard firmware == true else { return .firmware }
        guard helpers else { return .incomplete }
        return .ready
    }

    func notice(_ l: Lang) -> String {
        switch self {
        case .unsupported: l.t("需要 macOS 15 或更高版本和 Intel TGL 图形驱动。","Requires macOS 15 or later and Intel TGL graphics.")
        case .scanning: l.t("正在核对驱动和重启记录…","Checking driver and reset reports…")
        case .timeout: l.t("视频引擎超时，测试暂停。请运行体检并检查系统报告。","Video timeout. Tests paused. Check system reports.")
        case .hold: GPUHistory.holdAdvice(l)
        case .recentReset: l.t("近 24 小时内 GPU 报告有变动，测试已暂停。请先在本机概览运行体检。","GPU reports changed in the last 24 hours. Tests paused. Run a checkup first.")
        case .noReports: l.t("GPU 重启记录无法核实，测试已暂停。核对系统时间和报告后重新体检。","GPU reports unverified. Tests paused. Check the clock and reports, then repeat the checkup.")
        case .firmware: l.t("未确认 GuC / HuC 就绪。请核对驱动和固件。","GuC / HuC readiness unknown. Check driver and firmware.")
        case .incomplete: l.t("随包测试工具不完整。请恢复完整 App。","Missing helpers. Restore the full app bundle.")
        case .ready: ""
        }
    }
}

func hasTGLDriver() -> Bool {
    guard XeHost.current.isIntel else { return false }
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IntelAccelerator"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    let id = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    return id?.contains("AppleIntelTGLGraphics") == true
}

func detectSystemWideCCS() -> Bool {
    guard XeHost.current.isIntel else { return false }
    let path = "/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib"
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return false }
    return data.range(of: Data("xe_newTextureWithDescriptor".utf8)) != nil
}

enum CapabilityState: String, Codable, CaseIterable, Sendable {
    case available, setup, check, paused, unsupported
    func label(_ l: Lang) -> String {
        switch self {
        case .available: l.t("可直接用","Ready")
        case .setup: l.t("需配置","Setup")
        case .check: l.t("待确认","Verify")
        case .paused: l.t("已暂停","Paused")
        case .unsupported: l.t("不适用","N/A")
        }
    }
}

struct Capability: Identifiable, Encodable, Sendable {
    let id: String
    let state: CapabilityState
    let title, symbol, evidence, instructions: String
    let destination: String?

    static func initialSelection(_ items: [Self]) -> String {
        // Optional tools and pending display reads should not displace monitoring.
        items.first { $0.state == .paused }?.id ??
            items.first { $0.state == .available }?.id ?? items.first?.id ?? ""
    }
}

// Deliberately exclude device names, filesystem paths, boot arguments and raw logs.
struct CapabilityFacts: Sendable {
    var intel = false
    var hybrid: Bool?
    var tgl = false
    var recentOS = false
    var firmware, scheduled: Bool?
    var autoConfigured = false
    var manualUnverified = false
    var fixedBudget = false
    var driverMB: Int?
    var budget, target: Int?
    var limits: LimitPair?
    var supply: Supply?
    var power = PowerSetting.unavailable
    var energy = false
    var temperature = false
    var brightness: Int?
    var ddcPercentages = [Int]()
    var ddcFault: Brightness.Fault?
    var readingDDC = false
    var builtInOnly = false
    var mediaScan = MediaReportScan()
    var timedOut = false
    var helpers = false
    var systemCCS = false
    var ccs = CCSComponents.missing
    var studio = StudioReadiness.missing

    static func hasHelpers(in root: URL) -> Bool {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Contents/Helpers")
        return ["vdbox_hevc_encode","vdbox-y4m"].allSatisfy { fm.isExecutableFile(atPath:folder.appendingPathComponent($0).path) }
            && fm.isReadableFile(atPath:folder.appendingPathComponent("libVDBox.dylib").path)
            && fm.isReadableFile(atPath:root.appendingPathComponent("Contents/Resources/test10.ivf").path)
    }

    mutating func applyDDC(_ probe: Brightness.Scan) {
        readingDDC = false
        ddcFault = probe.fault
        brightness = probe.levels.first?.percent
        ddcPercentages = probe.levels.map(\.percent)
    }

    static func capture(timedOut: Bool = false, deferDDC: Bool = false) -> Self {
        var f = Self()
        f.intel = XeHost.current.isIntel
        if f.intel {
            if #available(macOS 15, *) { f.recentOS = true }
            let cpu = xeHybridCPU()
            if cpu >= 0 { f.hybrid = cpu == 1 }
            let snap = SiliconSnapshot.capture()
            f.tgl = hasTGLDriver()
            f.scheduled = snap.scheduled
            f.firmware = snap.firmware
            f.autoConfigured = arguments(sys("kern.bootargs")).contains("-wex-vram-auto")
            f.budget = snap.budgetReading?.metal
            f.driverMB = snap.budgetReading?.driver
            f.fixedBudget = snap.budgetReading?.fixed ?? false
            f.target = snap.budgetReading?.target
            if let r=snap.budgetReading { f.manualUnverified = r.conflict || r.manual != r.applied }
            f.energy = measurePackagePowerW() != nil
            f.temperature = xeCPUTemperature() > 0
            f.mediaScan = .capture()
            f.timedOut = timedOut
        }
        f.power = PowerSetting.read()
        switch f.power {
        case .pl1: f.limits = LimitPair.capture()
        case .lowPower: f.supply = Supply.read()
        case .unavailable: break
        }
        f.builtInOnly = Brightness.builtInOnly
        if !f.builtInOnly {
            if deferDDC { f.readingDDC = true }
            else { f.applyDDC(Brightness.probe()) }
        }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let binary = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        let app = Bundle.main.bundleURL
        let roots = app.pathExtension == "app" ? [app] :
            [binary?.appendingPathComponent("XeControl.app"), home.appendingPathComponent("Applications/XeControl.app"),
             URL(fileURLWithPath: "/Applications/XeControl.app")].compactMap { $0 }
        if let root = roots.first(where: { fm.fileExists(atPath: $0.path) }) {
            f.helpers = f.intel && hasHelpers(in: root) && MediaAudit.helperLink(in: root) == .linkedOnDisk
            f.studio = StudioReadiness.inspect(root)
        }
        if f.tgl { f.ccs = CCSComponents.current() }
        f.systemCCS = f.tgl && detectSystemWideCCS()
        return f
    }

    func items(_ l: Lang) -> [Capability] {
        var rows = [Capability]()
        let t = l.t
        func add(_ id:String,_ state:CapabilityState,_ title:String,_ icon:String,_ why:String,_ how:String,_ page:String? = nil) {
            rows.append(Capability(id:id,state:state,title:title,symbol:icon,evidence:why,instructions:how,destination:page))
        }
        if intel {
            add("telemetry",.available,t("实时监控与体检","Monitoring"),"waveform.path.ecg",
                t("CPU 使用率由系统计数器提供。","CPU usage comes from system counters.") + "\n" +
                t("温度","Temperature") + " · " + (temperature ? t("有读数","Detected") : t("暂无读数","Unavailable")) + "\n" +
                t("封装功耗","Package power") + " · " + (energy ? t("有读数","Detected") : t("暂无读数","Unavailable")),
                t("在概览按 ⌘D 体检。温度缺失时检查 SMC 传感器，功耗曲线需要驱动提供能耗计数器。空值不会按零处理。",
                  "Use ⌘D in Overview. Check SMC sensors for temperature and the driver energy counter for package power. Missing values stay blank."),"overview")
        } else {
            add("telemetry",.available,t("实时监控与体检","Monitoring"),"waveform.path.ecg",
                t("macOS 提供 CPU 使用率、内存压力和系统温控状态。","macOS reports CPU usage, memory pressure and thermal state."),
                t("在概览按 ⌘D 检查系统状态、图形设备和存储。","Press ⌘D in Overview to check system health, graphics and storage."),"overview")
        }
        add("efi",.available,t("EFI 离线检查","EFI inspection"),"doc.text.magnifyingglass",
            t("可检查任意目标机的配置副本，无需挂载启动分区。","Inspect a copy for any target without mounting the boot partition."),
            t("选择目标系统，拖入 EFI 副本或 config.plist，检查插件冲突和加载顺序。可添加第二份配置作对照。",
              "Choose a target OS and drop an EFI copy or config.plist. Review plug-ins and load order or compare two configurations."),"workshop")
        add("studio",studio.state,t("图像处理库","Image processing library"),"photo.on.rectangle.angled",
            studio.evidence(l),studio.next(l))
        switch power {
        case .pl1(let w):
            let ready = limits?.reversible == true && limits?.long == w
            add("power",ready ? .available : .check,t("硬件功耗上限","Hardware power limit"),"bolt",
                t("内核接口读回 PL1 为 \(w) W。","The kernel reports PL1 at \(w) W."),
                !ready ? t("当前仅可查看。须同时确认两个上限一致、未锁定且可恢复。","Read only. Confirm both limits match, are unlocked and can be restored.") : t("在电源页先预览目标值，确认散热和原值后再授权。PL1 是功耗上限，实际功耗请看性能页。",
                  "Preview a preset and check cooling and the original value before authorizing. See Performance for actual power."),"performance")
        case .lowPower(let enabled):
            add("power",supply == nil ? .check : .available,t("系统低电量模式","Low Power Mode"),"battery.75percent",
                (intel ? t("未发现 PL1 接口。","No PL1 interface. ") : "") + t("低电量模式","Low Power Mode") + (enabled ? t("已开启。"," is on.") : t("已关闭。"," is off.")),
                supply == nil ? t("无法确认当前供电方式，仅可查看。","Unknown power source. Read only.") :
                intel ? t("在电源页切换系统模式。它不提供硬件锁瓦，不能用档位推算实际功率。","Switch system mode under Power. This does not set a watt limit.") :
                t("在电源页预览并授权更改当前供电方式的低电量模式。","Preview and authorize changes to Low Power Mode for the active power source."),"performance")
        case .unavailable:
            add("power",.check,t("电源管理","Power controls"),"bolt",
                intel ? t("未读到 PL1 或低电量模式。","Neither PL1 nor Low Power Mode was detected.") : t("未读到低电量模式设置。","Low Power Mode setting unavailable."),
                intel ? t("先检查系统设置的电池或节能选项。仅在已验证的目标机上核对 WhateverXe 电源接口。","Inspect Battery or Energy settings. Verify the WhateverXe interface only on a supported target.") : t("在系统设置中查看电池或节能选项。","Inspect Battery or Energy settings in System Settings."))
        }
        if builtInOnly {
            add("ddc",.unsupported,t("外接屏亮度","External brightness"),"sun.max",
                t("当前只有内建屏幕。","Only a built-in screen is connected."),
                t("用系统控制中心调节背光。外接显示器连接后可重新检测。","Adjust the backlight in Control Center. Rescan after connecting a monitor."))
        } else if readingDDC {
            add("ddc",.check,t("外接屏亮度","Display brightness"),"sun.max",
                t("正在读取硬件亮度。其他检测结果已可查看。","Reading hardware brightness. Other results are ready."),
                t("等待显示器响应时仍可使用软件亮度。","Software brightness remains available while the monitor responds."),"graphics")
        } else {
            add("ddc",brightness == nil ? .check : .available,t("外接屏亮度","Display brightness"),"sun.max",
                ddcPercentages.count > 1 ? ddcPercentages.enumerated().map { "DDC/CI \($0.offset + 1) · \($0.element)%" }.joined(separator:"  ") :
                brightness.map { t("DDC/CI 响应，当前 \($0)%。","DDC/CI responded at \($0)%.") } ??
                   ddcFault?.summary(l) ?? t("未收到有效的 DDC/CI 响应，硬件亮度尚未验证。","No valid DDC/CI response. Hardware brightness remains unverified."),
                brightness == nil ? (ddcFault ?? .noReply).help(l) +
                    t(" 也可以在图形与显示页用软件亮度调暗画面。"," You can also dim the image with Software Brightness in Graphics & Display.") :
                    t("在图形与显示页查看显示器亮度。","View monitor brightness in Graphics & Displays."),"graphics")
        }
        guard intel else { return rows }
        let hybridState: CapabilityState = hybrid == false ? .unsupported : scheduled == true ? .available : hybrid == true ? .setup : .check
        add("hfi",hybridState,t("混合核调度","Hybrid scheduling"),"cpu",
            hybridState == .unsupported ? t("未报告 Intel 混合核架构。","No Intel hybrid topology reported.") :
            scheduled == true ? t("驱动报告 XeHFISchedActive 已启用。","XeHFISchedActive is set.") :
            t("未确认驱动正在调度 P 核与 E 核。","No confirmation of active hybrid scheduling."),
            hybridState == .unsupported ? t("保留现有调度方式，不要添加 HFI 启动参数。","Keep current scheduling and omit HFI flags.") :
            t("检查目标 CPU 的 HFI 支持，在 EFI 副本核对调度插件和 -wex-hfi-sched。仅在支持的驱动上启用，启动后用体检复核。",
              "Verify CPU HFI support, EFI scheduling plug-ins and -wex-hfi-sched. Use a compatible driver and check again after boot."), hybridState == .unsupported ? nil : scheduled == true ? "performance" : "workshop")
        let prerequisite = t("未检测到 Intel TGL 图形服务。","Intel TGL graphics service not detected.")
        let checkGPU = t("先确认核显型号和系统版本。仅在适配机型上按仓库指引安装驱动。WhateverXe 与 WhateverGreen 不可同时启用。",
                         "Identify the iGPU and OS first. Follow the matched profile only. Never enable WhateverXe and WhateverGreen together.")
        let match = !manualUnverified && budget != nil && budget == target && driverMB == target && autoConfigured && !fixedBudget
        add("vram", !tgl || fixedBudget ? .check : match ? .available : autoConfigured ? .check : .setup,
            t("共享显存预算","GPU working set"),"memorychip",
            !tgl ? prerequisite : fixedBudget ? t("已设置固定档。请勿叠加自动参数。","Fixed budget configured. Do not combine with automatic mode.") :
            t("驱动预算","Driver budget") + " · " + BudgetReading.amount(driverMB) + "\n" + t("当前 Metal 工作集","Metal working set") + " · " + (budget.map { "\($0) MiB" } ?? "—") +
            "\n-wex-vram-auto · " + (autoConfigured ? t("已配置","Configured") : t("未确认","Not confirmed")),
            !tgl ? checkGPU : match ?
            t("当前工作集符合本机的自动预算估算。无需调整。","Working set matches the local estimate. No change needed.") :
            t("先确认增强驱动支持自动预算，再用 EFI 检查页对照本机内存。重启后核对 Intel 核显与工作集。不要照抄固定容量。",
              "Verify driver support and estimate from actual RAM in Graphics & Display. Recheck the Intel GPU and working set after boot."),"graphics")
        add("ccs",!tgl ? .unsupported : systemCCS || ccs.executable != nil ? .check : .setup,
            t("显存无损压缩 · CCS_E","Lossless GPU compression · CCS_E"),"square.stack.3d.up",
            !tgl ? prerequisite : systemCCS ? t("检测到驱动中的纹理压缩组件。","Texture compression component found in the driver.") :
            ccs.executable != nil ? t("检测到配套测试工具。","Optional test tools found.") :
            t("未检测到配套组件。","Optional component not detected."),
            t("部分纹理可以无损压缩，减少读写显存时的数据量。这项检查只识别组件，无法判断当前应用是否使用压缩或节省了多少带宽，无需手动开启。",
              "Some textures can be compressed without loss to reduce memory traffic. This checks for components only. Usage and bandwidth savings are unmeasured. No action is needed."))
        let gate = MediaGate.evaluate(supported:recentOS && tgl,scanned:true,timedOut:timedOut,resets:mediaScan.history,firmware:firmware,helpers:helpers)
        let mediaState: CapabilityState = !recentOS ? .unsupported : !tgl ? .check :
            gate.testsPaused ? .paused :
            !helpers || firmware == false ? .setup : firmware == nil ? .check : .available
        let why = gate == .ready ? t("驱动、固件与内置工具就绪，未验证稳定性。","Driver, firmware and tools detected. Stability unverified.") : mediaScan.notice(gate,l)
        let how = mediaState == .paused ? t("停止测试。打开「控制台」检查 GPU 重启报告和 VCS0 记录，保存出错时的任务与时间，避免反复重试。",
                                            "Stop testing. Review GPU resets and VCS0 in Console. Record the task and time. Avoid retries.") :
            !recentOS ? t("媒体实验要求 macOS 15 或更高版本。","Media Lab requires macOS 15 or newer.") :
            !tgl ? checkGPU : !helpers ? t("从完整 Intel 安装包恢复整个 App，勿单独拷贝可执行文件。","Restore the entire Intel app bundle with its helpers.") :
            firmware != true ? t("核对对应机型的 GuC / HuC 固件与驱动版本，先通过只读体检。","Check matched GuC / HuC firmware and driver versions. Run a checkup first.") :
            t("仅在可中断环境运行短样片。出现超时立即停止。","Use short samples on an interruptible system. Stop on timeout.")
        add("media",mediaState,t("视频编解码测试","Video codec tests"),"film",why,how,mediaState == .available ? "bench" : nil)
        return rows
    }
}

// DDC endpoints have no reliable association with NSScreen indices. Keep
// their transient registry identity in memory only and read back the same bus.
struct Brightness: Sendable, Equatable, Identifiable {
    let id: UInt64
    let value, maximum: Int
    var percent:Int { (value * 100 + maximum/2) / maximum }

    init?(id:UInt64, value:Int, maximum:Int) {
        guard id != 0, (1...65535).contains(maximum), (0...maximum).contains(value) else { return nil }
        self.id = id
        self.value = value
        self.maximum = maximum
    }

    enum Fault: Sendable {
        case noBus, noReply, noAck, nullReply, invalidReply, scanFailed
        func summary(_ lang: Lang) -> String {
            let t = lang.t
            switch self {
            case .noBus:
                return t("未能打开 DDC/CI 通道，硬件亮度尚未验证。", "Could not open a DDC/CI connection. Hardware brightness remains unverified.")
            case .noReply:
                return t("已打开 DDC/CI 通道，但未读到亮度值。硬件亮度尚未验证。", "The DDC/CI connection opened without a brightness reading. Hardware brightness remains unverified.")
            case .noAck:
                return t("显示器未响应本次 DDC/CI 亮度查询，硬件亮度尚未验证。", "The DDC/CI brightness query received no response. Hardware brightness remains unverified.")
            case .nullReply:
                return t("DDC/CI 返回空应答，硬件亮度尚未验证。", "DDC/CI returned an empty reply. Hardware brightness remains unverified.")
            case .invalidReply:
                return t("已收到数据，但亮度读数无效。硬件亮度尚未验证。", "The reply contained an invalid reading. Hardware brightness remains unverified.")
            case .scanFailed:
                return t("无法确认显示端口，硬件亮度尚未验证。", "Could not identify the display ports. Hardware brightness remains unverified.")
            }
        }
        func help(_ lang: Lang) -> String {
            if self == .scanFailed {
                return lang.t("请等连接稳定后重新检测。", "Rescan once the connection is stable.")
            }
            return lang.t("请在显示器菜单中确认已开启 DDC/CI，用 HDMI 或 DP 直连后重新检测。", "Check that DDC/CI is enabled in the monitor menu, connect directly via HDMI or DisplayPort, then rescan.")
        }
        func message(_ lang: Lang) -> String {
            summary(lang) + (lang == .zh ? "" : " ") + help(lang)
        }
    }
    struct Scan: Sendable {
        let levels: [Brightness]
        let fault: Fault?
        init(_ raw:[XeDDCReading], count:Int, status:Int32) {
            if count == 0 {
                levels = []
                switch Int(status) {
                case XE_DDC_NO_BUS: fault = .noBus
                case XE_DDC_NO_REPLY: fault = .noReply
                case XE_DDC_NO_ACK: fault = .noAck
                case XE_DDC_NULL_REPLY: fault = .nullReply
                case XE_DDC_INVALID_REPLY: fault = .invalidReply
                default: fault = .scanFailed
                }
                return
            }
            guard count > 0, count <= raw.count, status == XE_DDC_READY else {
                levels = []; fault = .scanFailed; return
            }
            let found = raw.prefix(count).compactMap {
                Brightness(id:$0.endpoint,value:Int($0.current),maximum:Int($0.maximum))
            }
            guard found.count == count, Set(found.map(\.id)).count == count else {
                levels = []; fault = .scanFailed; return
            }
            levels = found.sorted { $0.id < $1.id }
            fault = nil
        }
    }
    static func probe(trace: Bool = false) -> Scan {
        var raw = Array(repeating:XeDDCReading(),count:32)
        var status: Int32 = -1
        let capacity = Int32(raw.count)
        let count = trace ? xeDDCProbeTrace(&raw,capacity,&status) : xeDDCProbe(&raw,capacity,&status)
        return Scan(raw,count:Int(count),status:status)
    }
    // Both GUI surfaces use this single lane, outside Swift's cooperative
    // pool. A cancelled view may discard a queued read. A transaction that
    // has touched IOKit always finishes before another scan or write starts.
    static let io = DispatchQueue(label:"local.xecontrol.ddc")
    final class PendingTransfer: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let connected: @Sendable () -> Bool
        init(connected: @escaping @Sendable () -> Bool = { true }) { self.connected = connected }
        func cancel() { lock.withLock { cancelled = true } }
        func wanted() -> Bool { connected() && lock.withLock { !cancelled } }
    }
    static func readInBackground(_ read: @escaping @Sendable () -> Scan = { probe() }) async -> Scan? {
        guard !Task.isCancelled else { return nil }
        let pending = PendingTransfer()
        let stream = AsyncStream<Scan> { output in
            output.onTermination = { _ in pending.cancel() }
            io.async {
                defer { output.finish() }
                guard pending.wanted() else { return }
                output.yield(read())
            }
        }
        for await scan in stream { return Task.isCancelled ? nil : scan }
        return nil
    }
    static func readContrast(endpoint:UInt64) async -> Brightness? {
        await withCheckedContinuation { continuation in
            io.async {
                var sample = XeDDCReading()
                guard xeDDCReadContrast(endpoint,&sample) == 0, sample.endpoint == endpoint else {
                    continuation.resume(returning:nil)
                    return
                }
                continuation.resume(returning:Brightness(id:endpoint,value:Int(sample.current),maximum:Int(sample.maximum)))
            }
        }
    }

    enum Feature { case brightness, contrast }
    func applyInBackground(_ percent:Int, pending:PendingTransfer, feature:Feature = .brightness) async -> Outcome {
        await withCheckedContinuation { continuation in
            Self.io.async {
                // A queued adjustment may outlive the display topology that
                // authorized it. Never interrupt write + verify once begun.
                continuation.resume(returning:pending.wanted() ? self.apply(percent,pending:pending,feature:feature) : .unchanged)
            }
        }
    }
    static func read() -> [Self] { probe().levels }

    func requested(_ percent:Int) -> Self? {
        guard (0...100).contains(percent) else { return nil }
        return Self(id:id,value:(percent * maximum + 50) / 100,maximum:maximum)
    }
    func verify(_ percent:Int, readback:Int?) -> Bool {
        guard let readback else { return false }
        return requested(percent)?.value == readback
    }
    // Coarse displays expose every physical level. Fine displays accept
    // percent input. Show the actual raw level in either case.
    var sliderMaximum: Int { min(maximum,100) }
    var sliderPosition: Int { maximum < 100 ? value : percent }
    func sliderTarget(_ position:Int) -> Self? {
        guard (0...sliderMaximum).contains(position), position != sliderPosition else { return nil }
        let pct = (position * 100 + sliderMaximum / 2) / sliderMaximum
        guard let target = requested(pct), target.value != value else { return nil }
        return target
    }
    var levelLabel: String { "\(percent)% (\(value)/\(maximum))" }

    enum Outcome: Sendable {
        case verified(Brightness), unchanged, unconfirmed, different(Brightness)
        func message(_ lang:Lang) -> String {
            let t = lang.t
            switch self {
            case let .verified(display): return t("已核对亮度 \(display.percent)%","Verified \(display.percent)% brightness")
            case .unchanged: return t("连接或原读数已变化，本次未写入。请重新检测。","Connection or initial reading changed. No write. Rescan the display.")
            case .unconfirmed: return t("未能确认写入结果。请先查看显示器菜单，再重新检测。","Write unconfirmed. Check the monitor menu before rescanning.")
            case let .different(display): return t("实际读回 \(display.percent)%，与目标不同。请核对显示器后重新检测。","Read back \(display.percent)%, different from target. Check the display and rescan.")
            }
        }
    }
    func outcome(_ percent:Int, status:Int32, actual:Int32) -> Outcome {
        if status == XE_DDC_UNCHANGED { return .unchanged }
        guard let result = Self(id:id,value:Int(actual),maximum:maximum) else { return .unconfirmed }
        if status == XE_DDC_VERIFIED && verify(percent,readback:result.value) { return .verified(result) }
        if status == XE_DDC_DIFFERENT && !verify(percent,readback:result.value) { return .different(result) }
        return .unconfirmed
    }
    func apply(_ percent:Int, pending:PendingTransfer = .init(), feature:Feature = .brightness) -> Outcome {
        guard (0...100).contains(percent) else { return .unchanged }
        let expected = XeDDCReading(endpoint:id,current:Int32(value),maximum:Int32(maximum))
        var actual:Int32 = -1
        let status = withExtendedLifetime(pending) {
            let adjust = feature == .contrast ? xeDDCApplyContrastChecked : xeDDCApplyChecked
            return adjust(expected,Int32(percent),&actual,{ context in
                guard let context else { return 0 }
                return Unmanaged<PendingTransfer>.fromOpaque(context).takeUnretainedValue().wanted() ? 1 : 0
            },Unmanaged.passUnretained(pending).toOpaque())
        }
        return outcome(percent,status:status,actual:actual)
    }
}

extension Brightness {
    // Only skip I/O when CoreGraphics positively identifies every online display.
    static var builtInOnly: Bool {
        var displays = [CGDirectDisplayID](repeating:0,count:32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success,
              count > 0, count < displays.count else { return false }
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsBuiltin($0) != 0 }
    }
}
