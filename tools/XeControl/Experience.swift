import SwiftUI
import AppKit

struct Scheduling: Sendable {
    let p,e: Int?
    let selectedP, selectedE, native: UInt64?
    let active: Bool
    static func capture() -> Self { Self(gpuProperties()) }
    init(_ props:[String:Any]) {
        active = (props["XeHFISchedActive"] as? NSNumber)?.boolValue == true
        p = (props["XeHFISchedPCores"] as? NSNumber)?.intValue
        e = (props["XeHFISchedECores"] as? NSNumber)?.intValue
        let raw = props["XeHFISchedStats"] as? Data
        func count(_ offset:Int) -> UInt64? {
            guard let raw, raw.count == 32 else { return nil }
            return raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:offset,as:UInt64.self).littleEndian }
        }
        selectedP = count(0)
        selectedE = count(8)
        native = count(16)
    }
}

enum Workload: String, Codable, CaseIterable {
    case editing, browser, images, compiling, everyday, inference
    var interactive: Bool { self == .editing || self == .browser || self == .everyday }
    func name(_ l:Lang)->String {
        switch self {
        case .editing: l.t("视频剪辑","Editing")
        case .browser: l.t("浏览器","Browser")
        case .images: l.t("批量图片","Images")
        case .inference: l.t("AI 推理","AI inference")
        case .compiling: l.t("编译","Compiling")
        case .everyday: l.t("日常","Everyday")
        }
    }
}

// Read-only observations. A missing kernel limit is normal on Macs without
// the Intel control. Never replace it with an inferred wattage or zero.
struct RecordedPowerPolicy:Codable,Sendable,Equatable {
    let limitW:Int?
    let lowPower:Bool
    var changed=false
    func label(_ lang:Lang)->String {
        let t=lang.t
        if changed {
            return t("录制中电源条件有变化。保持功率上限和低电量模式不变后再测。",
                     "Power conditions changed during recording. Repeat with the same power limit and Low Power Mode.")
        }
        let limit=limitW.map{t("CPU 功率上限 ","CPU power limit ")+"\($0) W"}
        let mode=lowPower ? t("低电量模式已开启","Low Power Mode on"):t("低电量模式已关闭","Low Power Mode off")
        return [limit,mode].compactMap{$0}.joined(separator:" · ")
    }
}

// A bounded accumulator survives chart eviction and pauses. Never retain raw
// workload samples beyond the chart window or count missing sensors as zero.
struct SessionTotals {
    private(set) var first: Date?
    private(set) var points = 0, elevated = 0, knownPressure = 0
    private(set) var peakMiB: Double?, peakWatts: Double?, peakTemp: Double?
    private(set) var criticalCount = 0, thermalSamples = 0, thermalAlerts = 0
    private(set) var powerPolicy:RecordedPowerPolicy?
    private var previous: Date?
    private(set) var activeSeconds = 0.0, joules = 0.0, poweredSeconds = 0.0
    private(set) var gaps = 0
    private var cpuSum = 0.0, cpuCount = 0
    var meanCPU: Double? { cpuCount == 0 ? nil : cpuSum / Double(cpuCount) }
    mutating func add(_ sample:Reading) {
        if points==0 {powerPolicy=sample.powerPolicy}
        else if powerPolicy != sample.powerPolicy {
            if powerPolicy==nil {powerPolicy=sample.powerPolicy}
            powerPolicy?.changed=true
        }
        if first == nil { first = sample.time }
        if let previous {
            if sample.predecessor == previous, let seconds = sample.interval {
                activeSeconds += seconds
                if let n = sample.watts { peakWatts = max(n,peakWatts ?? n) }
                if let n = sample.cpu { cpuSum += n; cpuCount += 1 }
                if let power = sample.watts {
                    poweredSeconds += seconds
                    joules += power * seconds
                }
            } else { gaps += 1 }
        }
        previous = sample.time
        points += 1
        if let level = sample.graphics?.pressure, level != .unknown {
            knownPressure += 1
            if level == .warning || level == .critical { elevated += 1 }
        }
        if sample.graphics?.pressure == .critical { criticalCount += 1 }
        if let alert = sample.thermalAlert {
            thermalSamples += 1
            if alert { thermalAlerts += 1 }
        }
        if let n = sample.sharedMiB { peakMiB = max(n,peakMiB ?? n) }
        if let n = sample.temperature { peakTemp = max(n,peakTemp ?? n) }
    }
}

struct SessionSummary: Codable, Identifiable {
    let id: Date
    let workload: Workload
    let points, elevated, knownPressure: Int
    let peakMiB, peakWatts, peakTemp, meanCPU: Double?
    // Optional so existing 2.0 and 2.1 summaries still decode.
    let activeSeconds, packageWh, energySeconds: Double?
    let gaps: Int?
    var appUsage: AppUsage?
    var cpuThreads:Int?
    var appRequested: Bool?
    var context: WorkContext?
    var criticalCount: Int?
    var thermalSamples: Int?
    var thermalAlerts: Int?
    var powerPolicy:RecordedPowerPolicy?
    var completeEnergy: Bool {
        guard let duration = activeSeconds, duration > 0, let seconds = energySeconds,
              packageWh != nil, gaps == 0 else { return false }
        return abs(seconds-duration) < 0.000001
    }
    init?(_ samples:[Reading],workload:Workload) {
        var totals = SessionTotals()
        for sample in samples { totals.add(sample) }
        self.init(totals,workload:workload)
    }
    init?(_ totals:SessionTotals,workload:Workload) {
        guard let first = totals.first, totals.points >= 2 else { return nil }
        id = first
        self.workload = workload
        points = totals.points
        elevated = totals.elevated
        knownPressure = totals.knownPressure
        peakMiB = totals.peakMiB
        peakWatts = totals.peakWatts
        peakTemp = totals.peakTemp
        meanCPU = totals.meanCPU
        activeSeconds = totals.activeSeconds
        packageWh = totals.poweredSeconds > 0 ? totals.joules/3600 : nil
        energySeconds = totals.poweredSeconds
        gaps = totals.gaps
        criticalCount = totals.criticalCount
        thermalSamples = totals.thermalSamples
        thermalAlerts = totals.thermalAlerts
        powerPolicy = totals.powerPolicy
    }
}

struct PerformancePage: View {
    let lang: Lang
    @ObservedObject var history: TrendHistory
    let topology: Scheduling?
    var navigate: ((SectionTab)->Void)? = nil
    var center: ControlCenter? = nil
    var suggestion: Binding<PowerProfile?>? = nil
    var engineeringMode: Bool = XeMode.defaultEngineering
    @State private var showingHistory = false
    var body: some View {
        let t = lang.t
        ScrollViewReader { proxy in
            XePage {
                if let start = history.start {
                    HStack {
                        Label(history.paused ? t("记录已暂停","Recording paused") : t("正在记录","Recording"),
                              systemImage:history.paused ? "pause.circle.fill" : "record.circle.fill")
                            .foregroundStyle(.red).fontWeight(.semibold)
                        Text(history.workload.name(lang))
                        Text(start,style:.timer).monospacedDigit()
                        Spacer()
                        Button(t("管理记录","Manage recording")) { showingHistory = true }
                    }.xeCardSurface(inset:12)
                }
                XePair(leading:680,trailing:460) {
                    LivePanel(lang:lang,history:history,focus:history.focus,showHistory:{ showingHistory = true })
                    if let center, let suggestion {
                        PowerProfileCard(session:center.power,refresh:{ center.refresh(lang) },lang:lang,suggestion:suggestion).id("power")
                    }
                }
                if let center, let suggestion {
                    if XeHost.current.isIntel {
                        ThermalCard(lang:lang,history:history)
                        if center.snapshot?.limit != nil { StrategyCard(lang:lang,suggestion:suggestion) }
                    }
                }
                AppFocusCard(lang:lang,history:history,focus:history.focus,navigate:navigate,engineeringMode:engineeringMode,showsAppFilter:false)
                if let center {
                    WakeSummary(lang:lang,monitor:center.wake)
                }
            }
            .sheet(isPresented:$showingHistory) {
                SessionHistorySheet(lang:lang,history:history,topology:topology,navigate:navigate,engineeringMode:engineeringMode)
            }
            .onChange(of:center?.focusPower, initial:true) { _, focus in
                if focus == true {
                    proxy.scrollTo("power",anchor:.top)
                    center?.focusPower = false
                }
            }
        }
    }
}


private struct SessionHistorySheet: View {
    let lang: Lang
    @ObservedObject var history: TrendHistory
    let topology: Scheduling?
    let navigate: ((SectionTab)->Void)?
    let engineeringMode: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showRecording = false
    @State private var reloadedAt: Date?
    @State private var review: SessionSummary?
    @State private var compare: SessionSummary?
    @State private var confirmClear = false
    @State private var copied = false
    private var saved:[SessionSummary] { history.records }
    private var navigateFromReview: ((SectionTab)->Void)? {
        guard let navigate else { return nil }
        return { page in
            dismiss()
            navigate(page)
        }
    }
    private func number(_ value:Double?,_ suffix:String)->String {
        value.map {String(format:"%.1f",$0)+suffix} ?? "—"
    }
    var body: some View {
        let t = lang.t
        VStack(spacing:14) {
            HStack {
                Text(t("记录管理","Session history")).font(.title2.bold())
                Spacer()
                Button(t("关闭","Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal,20)
            XePage {
                DisclosureGroup(t("录制与复测","Recording & retest"),isExpanded:$showRecording) {
                    WorkloadGuide(lang:lang,history:history,review:{ review = $0 },compare:{ compare = $0 })
                        .padding(.top,8)
                }
                Card(title:t("历史记录","Recent sessions"),subtitle:t("本机保留最近 20 次。","Latest 20 local sessions."),icon:"clock.arrow.circlepath",tint:.indigo) {
                    if let reloadedAt {
                        RefreshReadback(date:reloadedAt,
                            result:history.saveError ? t("读取失败","Reload failed") : t("已读取 \(saved.count) 条记录","\(saved.count) records loaded"),
                            warning:history.saveError)
                    }
                    if saved.isEmpty && !history.saveError { Text(t("保存后可在这里查看诊断和复测结果。","Save a session to review its findings here.")).foregroundStyle(.secondary) }
                    if history.saveError {
                        Text(t("另一窗口可能正在保存，或摘要已变化、无法读取。请稍后重新读取，核对后再决定是否清除。","History may be busy, changed or unreadable. Reload and review before clearing."))
                            .foregroundStyle(.orange)
                        Button(t("重新读取本机摘要","Reload local history")) {
                            history.reloadSaved()
                            reloadedAt = Date()
                        }
                        if history.start != nil {
                            Text(t("重新读取会保留当前采样。复测基准、恢复提醒或恢复决定已变化时无法合并。","Reload keeps live samples. A change to the baseline, note or restoration decision prevents merging a retest."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !saved.isEmpty || history.saveError {
                        HStack {
                            Text(t("共 \(saved.count) 条","\(saved.count) sessions")).foregroundStyle(.secondary)
                            Spacer()
                            Menu(t("管理记录","Manage sessions")) {
                                Button(copied ? t("已复制","Copied") : t("复制全部摘要","Copy all summaries")) {
                                    if let bytes = try? JSONEncoder().encode(saved) {
                                        copyToClipboard(String(decoding:bytes,as:UTF8.self))
                                        copied = true
                                    }
                                }
                                Button(t("清空记录","Clear sessions"),role:.destructive) { confirmClear = true }.disabled(history.start != nil)
                            }.fixedSize()
                                .confirmationDialog(t("清空本机负载记录？","Clear local sessions?"),isPresented:$confirmClear) {
                                    Button(t("清空","Clear"),role:.destructive) { history.clearSaved(); copied = false }
                                } message: {
                                    Text(t("旧版本的回滚副本也会删除。","The prior version’s rollback copy will also be removed."))
                                }
                        }
                        ForEach(saved) { item in
                            HStack {
                                VStack(alignment:.leading) {
                                    Text(item.workload.name(lang)).font(.headline)
                                    Text(item.id.formatted(date:.numeric,time:.standard)).font(.caption)
                                    if XeHost.current.isIntel && (item.peakMiB != nil || item.peakWatts != nil) {
                                        Text(t("共享内存峰值 ","Shared peak ")+number(item.peakMiB," MiB")+"  ·  "+t("功耗峰值 ","Power peak ")+number(item.peakWatts," W"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(t("CPU 均值 ","Mean CPU ")+number(item.meanCPU,"%")+"  ·  "+t("内存压力升高 ","Elevated pressure ") +
                                         "\(item.elevated)/\(item.knownPressure)").font(.caption).foregroundStyle(.secondary)
                                }.monospacedDigit().fixedSize(horizontal:false,vertical:true)
                                Spacer()
                                Button(t("诊断","Review")) { review = item }
                                Menu {
                                    Button(t("对比记录","Compare sessions")) { compare = item }
                                } label: {
                                    Image(systemName:"ellipsis.circle")
                                }.menuStyle(.borderlessButton).fixedSize()
                                    .accessibilityLabel(t("记录操作","Session actions"))
                            }
                        }
                    }
                }
                .sheet(item:$review) { item in
                    WorkloadReview(lang:lang,history:history,selected:item,navigate:navigateFromReview)
                }
                .sheet(item:$compare) { item in
                    ComparisonSheet(lang:lang,selected:item,records:saved)
                }
                if engineeringMode && XeHost.current.isIntel {
                    DisclosureGroup(t("处理器调度","CPU scheduling")) {
                        VStack(alignment:.leading,spacing:XeUI.cardGap) {
                            if let topology, topology.active {
                                Card(title:t("混合核调度","Hybrid scheduling"),subtitle:t("最近一次体检的累计选择次数。逻辑线程数不等于物理核心数。","Cumulative choices at last scan. These counts refer to logical CPUs."),icon:"cpu",tint:.teal) {
                                    HStack {
                                        Text(t("性能线程","P threads")+"  "+(topology.p.map(String.init) ?? "—"))
                                        Spacer()
                                        Text(t("能效线程","E threads")+"  "+(topology.e.map(String.init) ?? "—"))
                                        Spacer()
                                        Text("HFI / ITD").foregroundStyle(.secondary)
                                    }.font(.headline)
                                    if let p = topology.selectedP, let e = topology.selectedE, let native = topology.native {
                                        Text(t("性能优先 \(p) 次　能效优先 \(e) 次　系统调度 \(native) 次",
                                               "Performance \(p)   Efficiency \(e)   Native \(native)")).monospacedDigit()
                                        Text(t("计数不能反映最终驻留时间或应用提速。","These counts do not measure residency or speedup.")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            SchedulerCard(lang:lang)
                        }.padding(.top,8)
                    }
                }
            }
        }
        .padding(.top,18)
        .frame(width:660,height:560)
        .onAppear { showRecording = history.start != nil || saved.isEmpty || history.pendingRestore != nil || history.restoreError }
    }
}

extension DisplayResolution.ScreenListing {
    @MainActor var hasNotch: Bool {
        // macOS reports zero auxiliary areas once the camera band is hidden.
        if cameraBand { return true }
        return isBuiltin && NSScreen.screens.contains { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return id?.uint32Value == self.id && (screen.auxiliaryTopLeftArea != nil || screen.auxiliaryTopRightArea != nil)
        }
    }
}

extension DisplayResolution.ResolutionRow {
    var favoriteKey: String { size.id }

    func kind(_ lang: Lang) -> String {
        return choice.isNative ? lang.t("原生","Native") : lang.t("系统缩放","Scaled")
    }
}

struct ModeFavorites {
    typealias Row = DisplayResolution.ResolutionRow
    static let key = "xe.favoriteModes"
    #if XE_TEST
    @MainActor static let defaults = UserDefaults(suiteName:"xe.favorites.test.\(ProcessInfo.processInfo.processIdentifier)")!
    #else
    @MainActor static let defaults = UserDefaults.standard
    #endif

    let prefix: String?
    private let tokens: Set<String>
    private var matches = [String:Set<String>]()
    private(set) var unavailable = [String]()
    var rows: [Row] { catalog.filter { contains($0) } }
    private let catalog: [Row]

    private static func physical(_ token: String) -> Bool {
        if token.hasPrefix("2:") {
            return token.split(separator:"|").dropFirst(4).first == "system"
        }
        return !token.hasPrefix("v")
    }

    @MainActor static func migrate() {
        guard let stored = defaults.string(forKey:key) else { return }
        let valid = stored.split(separator:";").map(String.init).filter(physical).joined(separator:";")
        if valid != stored { defaults.set(valid,forKey:key) }
    }

    init(panelKey: String?, stored: String, catalog: [Row]) {
        self.catalog = catalog
        tokens = Set(stored.split(separator:";").map(String.init).filter(Self.physical))
        prefix = panelKey.map { "2:\($0):" }
        guard let prefix else { return }
        for token in tokens.sorted() {
            let row: Row?
            if token.hasPrefix("2:") {
                guard token.hasPrefix(prefix) else { continue }
                row = catalog.first { prefix + $0.exactKey == token }
            } else {
                let fields = token.split(separator:"|",omittingEmptySubsequences:false)
                let size = String(fields[0]).replacingOccurrences(of:" × ",with:"x")
                row = catalog.first {
                    guard $0.favoriteKey == size else { return false }
                    if fields.count == 1 { return true }
                    guard fields.count == 5 else { return false }
                    let mode = $0.choice
                    return Int(fields[2]) == mode.milliHz && String(mode.isHiDPI) == fields[4]
                }
            }
            if let row { matches[row.exactKey,default:[]].insert(token) }
            else { unavailable.append(token) }
        }
    }

    func contains(_ row: Row) -> Bool { matches[row.exactKey] != nil }
    func toggled(_ row: Row) -> String {
        var next = tokens
        if let prior = matches[row.exactKey] { next.subtract(prior) }
        else if let prefix { next.insert(prefix + row.exactKey) }
        return next.sorted().joined(separator:";")
    }
    func removing(_ token: String) -> String { tokens.subtracting([token]).sorted().joined(separator:";") }
    func label(_ token: String, lang: Lang) -> String {
        guard let prefix, token.hasPrefix(prefix) else { return lang.t("旧版收藏","Legacy") + " · " + token }
        let parts = token.dropFirst(prefix.count).split(separator:"|")
        guard parts.count == 6, let hz = Int(parts[2]) else { return lang.t("未知模式","Unknown mode") }
        let density = parts[3] == "2" ? "HiDPI" : "1×"
        let area = parts[5] == "1" ? lang.t(" · 隐藏刘海"," · Below camera") : ""
        let rate = hz == 0 ? lang.t("系统刷新率","System rate") : "\(Double(hz)/1000) Hz"
        return "\(parts[0]) · \(density) · \(rate)" + area
    }
}

extension DisplayPreview {
    func canChoose(on screen: Listing) -> Bool {
        seconds == 0 && !blocked && screen.editable && screen.canReselectCurrent
    }

    func rows(on screen: Listing, includeOtherRatios: Bool = false) -> [DisplayResolution.ResolutionRow] {
        let high = preferredDensity(on:screen)
        var result = screen.resolutionRows(hiDPI:high,notch:screen.hasNotch,
            includeOtherRatios:includeOtherRatios)
        if let current = screen.current, current.isHiDPI != high {
            // The current desktop remains checked. Use the HiDPI toggle for a same-size change.
            result.removeAll { $0.size == current.size }
            result.append(.init(size:current.size,choice:current,
                inset:screen.hasNotch && !current.matchesNativeAspect,hiDPI:current.isHiDPI))
        }
        return result.sorted { ($0.size.width,$0.size.height) > ($1.size.width,$1.size.height) }
    }

    // The compact menu keeps one row per size. The chooser and saved modes
    // need every selectable refresh and both backing densities.
    func modeCatalog(on screen: Listing) -> [DisplayResolution.ResolutionRow] {
        let notch = screen.hasNotch
        let modes = screen.selectableModes(includeInset:notch,includeOtherRatios:true)
        let high = preferredDensity(on:screen)
        return [high,!high].flatMap { density -> [DisplayResolution.ResolutionRow] in
            return modes.filter { $0.isHiDPI == density }.map {
                DisplayResolution.ResolutionRow(size:$0.size,choice:$0,inset:notch && !$0.matchesNativeAspect,hiDPI:density)
            }.sorted { ($0.size.width,$0.size.height) > ($1.size.width,$1.size.height) }
        }
    }

    func favoriteRows(on screen: Listing) -> [DisplayResolution.ResolutionRow] {
        guard let stored = ModeFavorites.defaults.string(forKey:ModeFavorites.key), !stored.isEmpty,
              let key = DisplayResolution.panelKey(screen,in:visibleScreens()) else { return [] }
        return ModeFavorites(panelKey:key,stored:stored,catalog:modeCatalog(on:screen)).rows
    }

    func chooseFavorite(_ row: DisplayResolution.ResolutionRow, on screen: Listing, lang: Lang) {
        let inventory = visibleScreens()
        guard canChoose(on:screen), inventory.contains(screen),
              let key = DisplayResolution.panelKey(screen,in:inventory),
              let stored = ModeFavorites.defaults.string(forKey:ModeFavorites.key),
              let resolved = ModeFavorites(panelKey:key,stored:stored,catalog:modeCatalog(on:screen)).rows
                .first(where:{ $0.exactKey == row.exactKey }), !selected(resolved,on:screen) else { return }
        applyRow(resolved,on:screen,inventory:inventory,lang:lang)
    }

    func resolutionHint(on screen: Listing, lang: Lang) -> String {
        let high = preferredDensity(on:screen)
        if high != density(on:screen) {
            return high ? lang.t("切换尺寸时使用 HiDPI","New sizes use HiDPI")
                : lang.t("切换尺寸时使用 1×","New sizes use 1×")
        }
        return high
            ? lang.t("仅显示支持 HiDPI 的尺寸","HiDPI sizes only")
            : lang.t("仅显示支持 1× 的尺寸","1× sizes only")
    }

    func densityLabel(_ row: DisplayResolution.ResolutionRow, on screen: Listing) -> String? {
        guard row.hiDPI != preferredDensity(on:screen) else { return nil }
        return row.hiDPI ? "HiDPI" : "1×"
    }

    func selected(_ row: DisplayResolution.ResolutionRow, on screen: Listing) -> Bool {
        row.choice.id == screen.current?.id
    }

    func choose(_ row: DisplayResolution.ResolutionRow, on screen: Listing, inventory:[Listing], lang:Lang) {
        guard canChoose(on:screen), inventory.contains(screen), !selected(row,on:screen),
              let resolved = modeCatalog(on:screen).first(where: { $0.exactKey == row.exactKey }),
              resolved.choice == row.choice, resolved.hiDPI == preferredDensity(on:screen) else { return }
        applyRow(resolved,on:screen,inventory:inventory,lang:lang)
    }

    private func applyRow(_ resolved: DisplayResolution.ResolutionRow, on screen: Listing, inventory:[Listing], lang:Lang) {
        select(resolved.choice,on:screen,inventory:inventory,lang:lang)
    }
}

struct ResolutionChooser: View {
    typealias Row = DisplayResolution.ResolutionRow
    enum Source: CaseIterable {
        case notch, otherRatios
        func title(_ l:Lang) -> String {
            switch self {
            case .notch: l.t("刘海","Notch")
            case .otherRatios: l.t("其他比例","Other ratios")
            }
        }
    }
    let screen: DisplayResolution.ScreenListing
    let lang: Lang
    @State private var sources: Set<Source>
    @State var query = ""
    @State var savedOnly = false
    let choose: (Row?) -> Void
    @AppStorage(ModeFavorites.key,store:ModeFavorites.defaults) private var stored = ""
    @ObservedObject private var preview = DisplayPreview.shared
    let panelKey: String?

    init(screen: DisplayResolution.ScreenListing, lang: Lang, sources: Set<Source>? = nil,
         inventory: [DisplayResolution.ScreenListing]? = nil, choose: @escaping (Row?) -> Void) {
        self.screen = screen
        self.lang = lang
        self.choose = choose
        self.panelKey = DisplayResolution.panelKey(screen,in:inventory ?? DisplayPreview.shared.visibleScreens())
        var initial = Set<Source>()
        if screen.hasNotch && screen.current?.matchesNativeAspect == true { initial.insert(.notch) }
        if !screen.isBuiltin && screen.current?.matchesNativeAspect == false { initial.insert(.otherRatios) }
        _sources = State(initialValue:sources ?? initial)
    }

    // Only modes covering the camera band belong in the full-height list.
    static func includes(_ row: Row, sources: Set<Source>, hasNotch: Bool) -> Bool {
        !hasNotch || sources.contains(.notch) != row.inset
    }

    private func badges(_ row: Row) -> [String] {
        var tags = [row.kind(lang)]
        if savedOnly {
            tags.append(row.hiDPI ? "HiDPI" : "1×")
            if screen.hasNotch { tags.append(row.inset ? lang.t("隐藏刘海","Inset") : lang.t("全高","Full")) }
        } else if let density = preview.densityLabel(row,on:screen) { tags.append(density) }
        if !screen.isBuiltin && !row.choice.matchesNativeAspect {
            tags.append(lang.t("可能有黑边","May show black bars"))
        }
        let choice = row.choice
        tags.append(choice.milliHz > 0 ? choice.hz + " Hz" : lang.t("系统刷新率","System rate"))
        if row.choice.pixels == screen.native && row.size == screen.standard {
            tags.append(lang.t("默认","Default"))
        }
        return tags
    }

    private func matches(_ row: Row) -> Bool {
        guard savedOnly || Self.includes(row,sources:sources,hasNotch:screen.hasNotch) else { return false }
        guard !query.isEmpty else { return true }
        func compact(_ s:String)->String {
            s.lowercased().replacingOccurrences(of:"×",with:"x").filter { !$0.isWhitespace }
        }
        return compact(([row.size.label] + badges(row)).joined(separator:" ")).contains(compact(query))
    }

    private func filter(_ source:Source) -> some View {
        let active = sources.contains(source)
        return Button {
            if active { sources.remove(source) } else { sources.insert(source) }
        } label: {
            HStack(spacing:5) {
                if active { Image(systemName:"checkmark").font(.system(size:10,weight:.bold)) }
                Text(source.title(lang)).font(.system(size:12,weight:.medium))
            }
            .frame(width:lang == .en ? 109 : 84,height:28)
            .foregroundStyle(active ? XeUI.brand : Color.secondary)
            .background(active ? XeUI.brand.opacity(0.11) : Color.secondary.opacity(0.08),in:Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(active ? lang.t("显示","Shown") : lang.t("隐藏","Hidden"))
        .help(filterHelp(source))
    }

    private func filterHelp(_ source: Source) -> String {
        switch source {
        case .notch: lang.t("开启时，桌面延伸到刘海两侧。关闭时，桌面在摄像头下方。","On fills both sides of the notch. Off uses the area below the camera.")
        case .otherRatios: lang.t("显示其他宽高比的系统分辨率，可能有黑边","Show system resolutions with other aspect ratios. Black bars may appear.")
        }
    }

    private func line(_ row: Row, favorites: ModeFavorites) -> some View {
        let selected = preview.selected(row,on:screen)
        let saved = favorites.contains(row)
        return HStack(spacing:8) {
            Button {
                choose(row)
            } label: {
                HStack(spacing:10) {
                    Image(systemName:"checkmark").font(.system(size:12,weight:.semibold)).frame(width:14)
                        .foregroundStyle(XeUI.brand).opacity(selected ? 1 : 0)
                    Text(row.size.label).font(.system(size:14,weight:.medium)).monospacedDigit()
                        .frame(width:130,alignment:.leading).foregroundStyle(selected ? XeUI.brand : Color.primary)
                    ForEach(badges(row),id:\.self) { badge in
                        Text(badge).font(.system(size:11)).foregroundStyle(.secondary)
                            .padding(.horizontal,7).padding(.vertical,3)
                            .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:5))
                    }
                    Spacer()
                }.frame(height:39).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(selected || !preview.canChoose(on:screen))
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                stored = favorites.toggled(row)
            } label: {
                Image(systemName:saved ? "star.fill" : "star").frame(width:26,height:28)
                    .foregroundStyle(saved ? Color.orange : Color.secondary).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(panelKey == nil).accessibilityLabel((saved ? lang.t("取消收藏","Unfavorite") : lang.t("收藏","Favorite"))+" "+row.size.label)
        }.padding(.horizontal,10).background(selected ? XeUI.brand.opacity(0.09) : Color.clear,in:RoundedRectangle(cornerRadius:9))
    }

    var body: some View {
        let t = lang.t
        let hasOtherRatios = !screen.isBuiltin && screen.reference != .unconfirmed && screen.selectableModes(includeOtherRatios:true)
            .contains { !$0.matchesNativeAspect }
        let catalog = preview.modeCatalog(on:screen)
        let favorites = ModeFavorites(panelKey:panelKey,stored:stored,catalog:catalog)
        let preferred = preview.preferredDensity(on:screen)
        let all = catalog.filter { row in
            (row.hiDPI == preferred || preview.selected(row,on:screen)) &&
                (!hasOtherRatios || sources.contains(.otherRatios) || row.choice.matchesNativeAspect)
        }
        let filtered = (savedOnly ? favorites.rows : all).filter(matches)
        let missing = savedOnly ? favorites.unavailable.filter {
            query.isEmpty || favorites.label($0,lang:lang).localizedCaseInsensitiveContains(query)
        } : []
        return VStack(alignment:.leading,spacing:13) {
            HStack {
                Text(t("选择分辨率","Choose resolution")).font(.system(size:16,weight:.semibold))
                if panelKey == nil {
                    Text(t("无法唯一识别屏幕，收藏不可用","Cannot identify this display. Favorites unavailable."))
                        .font(.caption).foregroundStyle(.secondary)
                } else if !savedOnly {
                    Text(preview.resolutionHint(on:screen,lang:lang)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { choose(nil) } label: { Image(systemName:"xmark").frame(width:24,height:24) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel(t("关闭","Close"))
            }
            HStack(spacing:9) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(t("搜索尺寸或标签","Search sizes or labels"),text:$query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query="" } label:{ Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel(t("清除","Clear"))
                }
            }.padding(.horizontal,12).frame(height:36)
                .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
            HStack(spacing:8) {
                if savedOnly {
                    Text(t("此屏幕的收藏 · 所有清晰度","Favorites for this display · All densities")).foregroundStyle(.secondary)
                } else {
                    if screen.hasNotch {
                        filter(.notch)
                        Text(sources.contains(.notch) ? t("显示到刘海两侧","Full height") : t("隐藏刘海","Hide notch"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if hasOtherRatios {
                        filter(.otherRatios)
                    }
                }
                Spacer()
                Text(t("\(filtered.count) 个模式","\(filtered.count) modes")).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Button { savedOnly.toggle() } label: {
                    Image(systemName:savedOnly ? "star.fill" : "star").frame(width:26,height:28)
                        .foregroundStyle(savedOnly ? Color.orange : Color.secondary)
                }.buttonStyle(.plain).disabled(panelKey == nil).help(t("只看收藏","Show favorites only"))
                .accessibilityLabel(t("只看收藏","Show favorites only")).accessibilityAddTraits(savedOnly ? .isSelected : [])
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(filtered) { row in line(row,favorites:favorites).id(row.id) }
                        ForEach(missing,id:\.self) { token in
                            HStack {
                                Text(favorites.label(token,lang:lang)).lineLimit(1)
                                Spacer()
                                Text(t("暂不可用","Unavailable")).foregroundStyle(.secondary)
                                Button(t("删除","Remove")) { stored = favorites.removing(token) }.buttonStyle(.link)
                            }.padding(.horizontal,10).frame(height:39)
                        }
                    }
                }
                .task {
                    // Center the exact checked row once per presentation. Searching,
                    // starring and scrolling must never pull the user back to it.
                    guard let current = filtered.first(where:{ preview.selected($0,on:screen) }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(current.id,anchor:.center)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay {
                if filtered.isEmpty && missing.isEmpty {
                    VStack(spacing:12) {
                        Text(savedOnly ? t("没有匹配的收藏","No matching favorites") : t("没有匹配的尺寸","No matching sizes"))
                            .foregroundStyle(.secondary)
                        if screen.hasNotch, !savedOnly, query.isEmpty,
                           all.contains(where:{ Self.includes($0,sources:sources.symmetricDifference([.notch]),hasNotch:true) }) {
                            Button(sources.contains(.notch) ? t("查看隐藏刘海的尺寸","Show sizes without notch") : t("查看显示刘海的尺寸","Show full-height sizes")) {
                                sources.formSymmetricDifference([.notch])
                            }.buttonStyle(.link)
                        } else {
                            Button(t("重置筛选","Reset filters")) {
                                query=""
                                savedOnly=false
                                sources.remove(.otherRatios)
                            }.buttonStyle(.link)
                        }
                    }
                }
            }
        }.padding(22).frame(width:660,height:552).background(.background)
    }
}

struct DisplaySummary: View {
    @XePalette private var scheme:ColorScheme
    static let refresh = Notification.Name("XeControl.display.refresh")
    @State private var scannedAt: Date?
    typealias Listing = DisplayResolution.ScreenListing
    typealias Choice = DisplayResolution.ModeChoice
    let lang: Lang
    var engineeringMode: Bool = XeMode.defaultEngineering
    @ObservedObject private var preview = DisplayPreview.shared
    @State private var listings = [Listing]()
    @State private var screenNames = [CGDirectDisplayID:String]()
    @ObservedObject private var brightness=ScreenDimming.shared
    @State private var selecting: CGDirectDisplayID?

    var body: some View {
        let t = lang.t
        VStack(alignment:.leading,spacing:14) {
            if preview.transaction != nil, preview.seconds == 0, !preview.busy {
                HStack {
                    Label(t("显示模式待还原","Restore pending"),
                          systemImage: "rectangle.on.rectangle")
                        .font(.callout.weight(.medium)).monospacedDigit()
                    Spacer()
                    Button(t("恢复原桌面","Restore previous desktop")) { preview.revert(lang); update() }
                        .buttonStyle(.bordered)
                }
                .padding(10)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if !preview.status.isEmpty || preview.reconnectTitle != nil {
                HStack(spacing:10) {
                    Text(preview.status).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                    if let title = preview.reconnectTitle {
                        Button(title) { preview.restoreReconnected(lang) }
                            .controlSize(.small).fixedSize()
                    }
                }
            }
            if listings.isEmpty {
                Text(t("暂未检测到在线显示器","No online display detected")).foregroundStyle(.secondary)
            }
            ForEach(listings) { screen in
                screenSection(screen).xeCardSurface(hero:screen.id == CGMainDisplayID())
            }
            if brightness.failed {
                Label(t("调光层未能显示，请重新检查屏幕。","Dimming failed. Check the display again."),
                      systemImage:"exclamationmark.triangle").font(.callout)
            }
            let incomplete = listings.isEmpty || listings.contains { $0.role == .unresolved || (!$0.follows && $0.current == nil) }
            if incomplete || scannedAt != nil {
                HStack {
                    if incomplete {
                        Button { rescan() } label: {
                            Label(t("刷新显示器","Rescan"), systemImage: "arrow.clockwise")
                        }
                    }
                    if let scannedAt {
                        RefreshReadback(date:scannedAt,
                            result:incomplete ? t("显示信息不完整","Incomplete display data") :
                                t("在线显示器 \(listings.count) 台","\(listings.count) online"),
                            warning:incomplete)
                    }
                    Spacer()
                }.buttonStyle(.link).padding(.horizontal,6)
            }
            DisplayLightDetails(lang:lang).disabled(preview.sceneActive)
        }
        .onAppear { update() }
        .onReceive(NotificationCenter.default.publisher(for:Self.refresh)) { _ in rescan() }
        .onChange(of: lang) { _, _ in update() }
        .onChange(of: preview.busy) { _, busy in if !busy { update() } }
        .onChange(of: preview.seconds > 0) { _, _ in update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in update() }
    }

    private func screenSection(_ s: Listing) -> some View {
        let t = lang.t
        let title = MachineInfo.screenName(screenNames[s.id],builtin:s.isBuiltin,lang:lang)
        let display = brightness.desktops.first(where:{ $0.id == s.id })
        let number = "#\((listings.firstIndex { $0.id == s.id } ?? 0) + 1)"
        let panel = s
        let sizeTitle = switch panel.reference {
        case .native: t("面板","Panel")
        case .preferred: t("显示器首选","Display preference")
        case .systemDefault: t("系统默认渲染","Default rendering")
        case .unconfirmed: t("当前桌面","Current desktop")
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing:16) {
                MacPortrait(notebook:s.isBuiltin,width:108)
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:8) {
                        Text(title).font(.system(size:18,weight:.semibold))
                            .lineLimit(1).truncationMode(.middle)
                        if listings.count > 1 {
                            Text(number).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            if let display, !display.mirrored {
                                Button(t("定位","Identify")) { brightness.identify(display,title:number+"  "+title) }
                                    .buttonStyle(.link).fixedSize()
                            }
                        }
                    }
                    if s.missingModel && !s.follows && !DisplayResolution.isLANDesktop(s.id) {
                        Text(t("未读到显示器型号，部分分辨率可能不可用。请检查视频线。",
                               "Display model unavailable. Some resolutions may be missing. Check the video cable."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    } else {
                        Text(sizeTitle+" "+panel.native.label+(s.id==CGMainDisplayID() ? t(" · 主屏"," · Main") : ""))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }.modifier(DisplayColorHelp(displayID:s.id,lang:lang,
                    title:listings.count > 1 ? title+" · "+number : title))
                Spacer(minLength:0)
                if !preview.busy, !s.follows, s.role != .unresolved {
                    if let mode=s.current {
                        modeReadout(t("渲染像素","Rendered pixels"),mode.pixels.label,high:mode.isHiDPI)
                    }
                }
            }
            Divider()
            if s.follows {
                Text(t("正在镜像另一台屏幕，请在镜像源调整或先改为扩展显示。",
                       "Mirroring another screen. Adjust the source or switch to extended display first."))
                    .font(.caption).foregroundStyle(.secondary)
            } else if s.role == .unresolved {
                Text(t("屏幕未激活或镜像关系尚未确定，请稍后刷新。", "Inactive display or unresolved mirroring. Refresh when ready."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if s.editable && !s.canReselectCurrent && preview.transaction == nil {
                Text(t("当前模式不在可还原列表中，请先在系统显示器设置中选择默认模式。",
                       "Current mode cannot be auto-restored. Choose Default in Display Settings first."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if preview.busy {
                Text(t("正在切换显示模式…","Switching display mode…")).foregroundStyle(.secondary)
            } else if let current=s.current {
                HStack {
                    Label(t("此屏分辨率","Display resolution"),systemImage:"aspectratio")
                        .fontWeight(.medium)
                    Spacer()
                    Button {
                        selecting=s.id
                    } label: {
                        let label=current.sizeLabel
                        let kind=current.isHiDPI ? "HiDPI" : current.isNative ? t("原生","Native") : t("系统缩放","Scaled")
                        HStack(spacing:10) {
                            Text(label).monospacedDigit().fontWeight(.semibold)
                            Text(kind).font(.callout).foregroundStyle(.secondary)
                            Image(systemName:"chevron.up.chevron.down").font(.caption)
                        }.padding(.horizontal,11).frame(height:30)
                            .background(.background,in:RoundedRectangle(cornerRadius:8))
                            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(.primary.opacity(0.14)))
                    }.buttonStyle(.plain).disabled(!preview.canChoose(on:s))
                    .sheet(isPresented:Binding(get:{ selecting==s.id },set:{ if !$0 { selecting=nil } })) {
                        chooser(s)
                    }
                }.frame(height:27)
                Divider()
                controls(s,current)
            }
            Divider()
            if let display {
                DimmingRow(state:brightness,screen:display,lang:lang,
                    inline:true).disabled(preview.sceneActive).id(display.generation).id(scannedAt)
                if !s.isBuiltin && !display.mirrored && s.role == .independent {
                    DisplayWhitePointNotice(displayID:s.id,lang:lang)
                        .id(display.generation).id(scannedAt).disabled(preview.blocked)
                    DisclosureGroup(t("外屏音量","Display volume")) {
                        DisplayVolumeControls(displayID:s.id, lang:lang)
                            .id(display.generation).frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
                    }.disabled(preview.blocked)
                }
                if preview.sceneActive {
                    Text(t("正在应用显示方案，完成后可调整亮度。","Brightness controls resume after the display scene is applied."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Label(t("亮度","Brightness"),systemImage:"sun.max")
                    Text(s.follows ? t("镜像屏请在源屏调光。","Adjust dimming on the mirror source.") :
                         t("此屏没有可用的桌面，无法调光。","No active desktop for dimming on this display."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(t("重检","Rescan")) {
                        brightness.recheck()
                        rescan()
                        Task { await DisplayLight.shared.refresh() }
                    }.buttonStyle(.link).disabled(preview.sceneActive || preview.busy)
                }
            }
        }
    }

    private func modeReadout(_ name:String,_ value:String,high:Bool) -> some View {
        VStack(alignment:.trailing,spacing:5) {
            Text(name).font(.callout).foregroundStyle(.secondary)
            HStack(spacing:8) {
                if high {
                    Text("HiDPI").font(.system(size:11,weight:.semibold))
                        .foregroundStyle(XeUI.shade(scheme,0x075abc,0x99ceff))
                        .padding(.horizontal,7).padding(.vertical,3)
                        .background(Color.blue.opacity(0.12),in:Capsule())
                }
                Text(value).font(.system(size:16,weight:.medium)).monospacedDigit()
            }
        }.fixedSize().accessibilityElement(children:.combine)
    }

    private func controls(_ s:Listing,_ c:Choice)->some View {
        let t=lang.t
        let modes=s.selectableModes(includeInset:s.hasNotch).filter { $0.group==c.group }
        let available = preview.densityAvailable(on:s)
        let direct = c.isHiDPI || s.selectableModes(includeOtherRatios:true).contains { $0.isHiDPI && $0.size == c.size }
        let title = t("HiDPI 高清显示","HiDPI")
        return HStack(spacing:12) {
            Toggle(title,isOn:Binding(get:{ preview.density(on:s) },set:{ flag in
                preview.setDensity(flag,on:s,inventory:listings,lang:lang)
                DisplayConfirmation.present(lang, on:s.id)
            })).toggleStyle(.switch).disabled(!available)
                .accessibilityIdentifier("display.hidpi.toggle")
            let hint = direct ? t("系统直连","System mode") :
                t("当前尺寸只支持一种清晰度","One density at this size")
            if let target = HiDPIOverride.verifiedTarget(s,in:listings) {
                HiDPIControl(lang:lang,target:target,direct:direct,hint:hint,
                             repairPanel:DisplayPreview.nativeResetMode(s,in:listings) == nil ? nil : s,
                             sizeCount:Set(s.selectableModes().filter(\.isHiDPI).map(\.size)).count)
                    .disabled(preview.blocked || preview.sceneActive)
            } else {
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(t("刷新率","Refresh rate"))
            if modes.count < 2 || !preview.canChoose(on:s) {
                Text(rate(c)).monospacedDigit().fixedSize()
            } else {
                Menu(rate(c)) {
                    ForEach(modes) { choice in
                        Button(rate(choice)) {
                            preview.select(choice,on:s,inventory:listings,lang:lang)
                            DisplayConfirmation.present(lang, on:s.id)
                        }.disabled(choice.id == c.id)
                    }
                }.fixedSize()
            }
        }.frame(height:27)
    }

    func chooser(_ screen:Listing) -> some View {
        ResolutionChooser(screen:screen,lang:lang,inventory:listings) { row in
            selecting=nil
            guard let row else { return }
            let inventory=listings
            Task { @MainActor in
                await Task.yield()
                if row.hiDPI != preview.preferredDensity(on:screen) {
                    preview.chooseFavorite(row,on:screen,lang:lang)
                } else {
                    preview.choose(row,on:screen,inventory:inventory,lang:lang)
                }
                DisplayConfirmation.present(lang, on:screen.id)
            }
        }
    }

    private func rate(_ c: Choice) -> String {
        c.milliHz > 0 ? "\(c.hz) Hz" : lang.t("系统刷新率","System rate")
    }

    private func rescan() {
        update()
        scannedAt = Date()
    }

    private func update() {
        var names = [CGDirectDisplayID:String]()
        for screen in NSScreen.screens {
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[id.uint32Value] = screen.localizedName
            }
        }
        screenNames = names
        if !preview.busy { listings = preview.visibleScreens() }
    }
}

struct ThermalCard: View {
    let lang: Lang
    @ObservedObject var history: TrendHistory
    var body: some View {
        let t = lang.t
        let temp = history.samples.last?.temperature
        let heat = ProcessInfo.processInfo.thermalState
        let elevated = heat == .critical || heat == .serious
        Card(title:t("温度与散热","Thermal status"),icon:"thermometer.medium",tint:elevated ? .red : .orange) {
            HStack {
                Text(temp.map { String(format:"%.1f °C",$0) } ?? t("温度传感器不可用","Sensor unavailable"))
                    .font(.title2.monospacedDigit())
                Spacer()
                Text(elevated ? t("热压力高，请减少负载","High thermal pressure. Reduce load.") :
                     heat == .nominal ? t("系统热状态正常","Nominal thermal state") : t("关注温度变化","Monitor temperatures"))
            }
            if history.paused { Text(t("温度曲线已暂停","Temperature sampling paused")).font(.caption) }
        }
    }
}

// Keep suggested profiles local. A running application can only populate a preview.
struct StrategyCard: View {
    let lang: Lang
    @AppStorage("appPowerSuggestions") private var rules = [String:String]().encodedRules
    @State private var profile = PowerProfile.balanced
    @State private var apps = Set<String>()
    @State private var message = ""
    @Binding var suggestion: PowerProfile?
    private var entries:[String:String] {
        (try? JSONDecoder().decode([String:String].self,from:rules)) ?? [:]
    }
    var body: some View {
        let t = lang.t
        Card(title:t("按应用推荐功率档位","App power suggestions"),subtitle:t("本机只保存所选应用的标识和建议档位。应用启动后可预览，切换仍需授权。",
            "Only selected bundle IDs and presets are stored locally. Preview a running app’s suggestion before authorizing."),icon:"app.badge",tint:.purple) {
            HStack {
                Picker(t("推荐功率","Suggested power"),selection:$profile) {
                    ForEach(PowerProfile.allCases,id:\.self) { Text("\($0.watts) W").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:260)
                Spacer()
                Button(t("选择应用…","Choose app…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.application]
                    panel.directoryURL = URL(fileURLWithPath:"/Applications")
                    if panel.runModal() == .OK, let url = panel.url {
                        guard let id = Bundle(url:url)?.bundleIdentifier else {
                            message = t("无法读取应用标识","Bundle ID unavailable")
                            return
                        }
                        var next = entries
                        next[id] = profile.rawValue
                        rules = next.encodedRules
                        message = ""
                        rescan()
                    }
                }.buttonStyle(.borderedProminent)
            }
            if !message.isEmpty { Text(message).font(.caption) }
            ForEach(entries.keys.sorted(),id:\.self) { id in
                if let label = entries[id], let preset = PowerProfile(rawValue:label) {
                    HStack {
                        Image(systemName:"circle.fill").font(.caption2).foregroundStyle(apps.contains(id) ? Color.green : Color.secondary)
                        Text(id).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        Spacer()
                        Text("\(preset.watts) W")
                        Button(t("预览","Preview")) { suggestion = preset }.disabled(!apps.contains(id))
                        Button { var next = entries; next[id] = nil; rules = next.encodedRules } label: {
                            Image(systemName:"minus.circle")
                        }.buttonStyle(.plain).accessibilityLabel(t("移除建议","Remove suggestion"))
                    }
                }
            }
        }.task {
            while !Task.isCancelled {
                rescan()
                do { try await Task.sleep(for:.seconds(5)) } catch { break }
            }
        }
    }
    private func rescan() {
        apps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).intersection(entries.keys)
    }
}

private extension Dictionary where Key == String, Value == String {
    var encodedRules:Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

struct ConnectionsPage: View {
    let lang: Lang
    @ObservedObject var wake: WakeMonitor
    var body: some View {
        XePage {
            ContinuityCard(lang:lang)
        }
    }
}

struct ConnectionCheck: View {
    let lang: Lang
    let index: Int
    let title: String
    let reading: String
    let instructions: String
    var hint: String? = nil
    private var symbol: String {
        switch index {
        case 0: "dot.radiowaves.left.and.right"
        case 1: "doc.on.clipboard"
        case 2: "video"
        case 3: "moon"
        case 4: "keyboard"
        case 5: "waveform"
        default: "airplayvideo"
        }
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment:.leading,spacing:6) {
                Text(instructions)
                if let hint { Text(hint).foregroundStyle(.secondary) }
            }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(.top,6)
        } label: {
            HStack(spacing:10) {
                Image(systemName:symbol).foregroundStyle(XeUI.brand).frame(width:24)
                    .accessibilityHidden(true)
                Text(title).fontWeight(.semibold).fixedSize()
                Spacer(minLength:6)
                Text(reading).foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.padding(.vertical,3)
    }
}


/// One-click HiDPI (supersampled) modes for an identified display. Uses the standard macOS display
/// override file and the native administrator password dialog. Reversible, never touches SIP or kexts.
struct HiDPIControl: View {
    let lang: Lang
    @State private var state: HiDPIOverride.State?
    let target: HiDPIOverride.Target
    let direct: Bool
    let hint: String
    let repairPanel: DisplayResolution.ScreenListing?
    private var canRepair: Bool {
        #if arch(x86_64)
        return repairPanel != nil
        #else
        return false
        #endif
    }
    let sizeCount: Int
    private var status: String {
        let t = lang.t
        guard state == .ours else { return hint }
        if sizeCount == 0 { return t("已安装，未检测到 2×","Installed · no 2× modes detected") }
        return direct ? t("原生 2× · \(sizeCount) 档","Native 2× · \(sizeCount) sizes")
                      : t("请选择标有 HiDPI 的尺寸","Choose a HiDPI size")
    }
    @State private var details = false
    @State private var showResult = false
    @State private var message = ""
    @State private var busy = false
    @State private var needsUpdate = false

    private func refresh() {
        state = HiDPIOverride.state(target)
        needsUpdate = state == .ours && HiDPIOverride.needsUpdate(target)
    }
    private func runAdmin(_ shell: String) async -> Bool {
        await Task.detached {
            let escaped = shell.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
            let task = Process()
            task.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
            task.arguments = ["-e","do shell script \"\(escaped)\" with administrator privileges"]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return false }
            task.waitUntilExit()
            return task.terminationStatus == 0
        }.value
    }
    private enum Change { case install, update, remove }

    // A missing Dock can persist after the first login with new modes.
    // Only act on an explicit request, never during discovery or preview.
    private func restoreDock() {
        let t = lang.t
        let bundle = "com.apple.dock"
        let docks = NSRunningApplication.runningApplications(withBundleIdentifier:bundle)
        guard docks.count == 1, let dock = docks.first,
              dock.executableURL?.path == "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock",
              dock.processIdentifier > 1, !dock.isTerminated,
              kill(dock.processIdentifier,SIGTERM) == 0 else {
            message = t("无法刷新程序坞。请检查系统的程序坞设置。","Could not refresh the Dock. Check Dock settings.")
            showResult = true
            return
        }
        busy = true
        Task {
            defer { busy = false; showResult = true }
            for _ in 0..<12 {
                try? await Task.sleep(for:.milliseconds(250))
                if NSRunningApplication.runningApplications(withBundleIdentifier:bundle)
                    .contains(where:{ $0.processIdentifier != dock.processIdentifier && $0.isFinishedLaunching }) {
                    message = t("程序坞已重新启动。若仍不可见，请检查自动隐藏设置。",
                                "Dock restarted. If still hidden, check automatic hiding in Dock settings.")
                    return
                }
            }
            message = t("尚未确认程序坞重新启动，请稍后检查。","Dock restart not confirmed yet. Check again shortly.")
        }
    }

    private func apply(_ change: Change) {
        let enable = change != .remove
        guard !busy, HiDPIOverride.liveTarget(target.id) == target,
              HiDPIOverride.state(target) == (change == .install ? .absent : .ours),
              change != .update || HiDPIOverride.needsUpdate(target) else {
            message = lang.t("屏幕或文件已变化，请重新检查。","Display or file changed. Check again.")
            showResult = true
            refresh()
            return
        }
        busy = true
        Task {
            defer { busy = false; showResult = true }
            let t = lang.t
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let data = enable ? HiDPIOverride.payload(target) : FileManager.default.contents(atPath:HiDPIOverride.path(target))
            guard let data, (try? data.write(to:staged,options:.withoutOverwriting)) != nil else {
                message = t("无法准备此屏的配置。","Could not prepare the display configuration.")
                return
            }
            defer { try? FileManager.default.removeItem(at:staged) }
            let previous = staged.appendingPathExtension("previous")
            defer { try? FileManager.default.removeItem(at:previous) }
            let command: String
            switch change {
            case .install:
                command = HiDPIOverride.installCommand(target,staged:staged.path)
            case .remove:
                command = HiDPIOverride.removeCommand(target,staged:staged.path)
            case .update:
                guard let old = FileManager.default.contents(atPath:HiDPIOverride.path(target)),
                      HiDPIOverride.canUpgrade(target,previous:old),
                      (try? old.write(to:previous,options:.withoutOverwriting)) != nil else {
                    message = t("无法读取现有配置。","Could not read the existing configuration.")
                    return
                }
                command = HiDPIOverride.updateCommand(target,staged:staged.path,previous:previous.path)
            }
            let ok = await runAdmin(command)
            refresh()
            if ok && state == (enable ? .ours : .absent) && (change != .update || !needsUpdate) {
                if change == .update {
                    message = t("已补充原生尺寸。请保存工作并手动重启，再查看此屏的 HiDPI 尺寸。",
                                "Native sizes added. Save your work and restart manually, then check the HiDPI sizes for this display.")
                    return
                }
                message = enable
                    ? t("已安装此型号的配置。请保存工作并手动重启，再到此屏选择标有 HiDPI 的尺寸。可用尺寸由 macOS 决定。",
                        "Configuration installed. Save your work and restart manually, then select a HiDPI size on this display. macOS determines available sizes.")
                    : t("已移除此型号的配置。请保存工作并重启以刷新尺寸。","Configuration removed. Save your work and restart to refresh the mode list.")
            } else {
                message = t("未能确认更改。请检查授权和此型号已有的配置。","Change unconfirmed. Check authorization and existing settings for this model.")
            }

        }
    }
    var body: some View {
        let t = lang.t
        HStack(spacing:7) {
            if busy {
                ProgressView().controlSize(.small)
            } else if needsUpdate {
                Button(t("补充原生尺寸…","Add native sizes…")) { details = true }
                    .buttonStyle(.link).fixedSize()
                    .accessibilityIdentifier("display.hidpi.update")
            } else if state == .absent && !direct && !HiDPIOverride.sizes(target).isEmpty {
                Button(t("启用原生 HiDPI…","Enable native HiDPI…")) { details = true }
                    .buttonStyle(.link).fixedSize()
                    .accessibilityIdentifier("display.hidpi.setup")
            } else {
                Text(status).lineLimit(1).foregroundStyle(.secondary).help(status)
            }
            if state == .ours || state == .foreign || (direct && !HiDPIOverride.sizes(target).isEmpty) {
                Button { details = true } label: { Image(systemName:"info.circle") }
                    .buttonStyle(.borderless).help(t("管理原生 HiDPI","Manage native HiDPI"))
                    .accessibilityLabel(t("管理原生 HiDPI","Manage native HiDPI"))
            }
        }.font(.caption)
        .onAppear { refresh() }
        .onChange(of:target) { _,_ in details = false; refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .alert(t("原生 HiDPI","Native HiDPI"),isPresented:$details) {
            if state == .absent {
                Button(t("自动配置","Set Up Automatically")) { apply(.install) }
            } else if state == .ours {
                if needsUpdate {
                    Button(t("补充尺寸","Add sizes")) { apply(.update) }
                }
                #if arch(x86_64)
                if let repairPanel {
                    Button(t("修复唤醒黑边","Fix borders after wake")) {
                        DisplayPreview.shared.resetScaling(repairPanel,lang:lang)
                    }.disabled(LAN.shared.busy || DisplayScenes.shared.busy || DisplayLight.shared.adjusting)
                }
                #endif
                Button(t("重新启动程序坞","Restart Dock")) { restoreDock() }
                Button(t("移除配置","Remove"),role:.destructive) { apply(.remove) }
            }
            Button(t("取消","Cancel"),role:.cancel) {}
        } message: {
            switch state {
            case .absent:
                Text(t("XeControl 将按 \(target.native.label) 为此型号的所有屏幕生成并安装显示模式，启用系统高分辨率支持。请在系统提示时授权，保存工作后重启。再次打开此页会自动检查可用尺寸。切换后有 15 秒确认。",
                       "XeControl will generate and install modes for all displays of this \(target.native.label) model and enable system HiDPI. Approve the system prompt, save your work and restart. Reopen this page to check available modes automatically. You have 15 seconds to confirm a switch."))
            case .ours where needsUpdate:
                Text(t("将为此型号的所有屏幕补充中间尺寸。需管理员授权。请保存工作并手动重启，实际可用尺寸由 macOS 决定。",
                       "Adds intermediate sizes for all displays of this model. Administrator approval is required. Save your work and restart manually. macOS determines available sizes."))
            case .ours:
                Text((sizeCount > 0
                    ? t("已检测到 \(sizeCount) 个原生 HiDPI 尺寸。切换后 15 秒内未确认将自动还原。","Detected \(sizeCount) native HiDPI sizes. Unconfirmed changes revert in 15 seconds.")
                    : t("尚未检测到 2×。若刚安装，请保存工作后重启。重启后仍无可用尺寸时无需重复安装。","No 2× modes detected. Save and restart after setup. If still unavailable, do not reinstall."))
                    + (canRepair ? t("\n\n若唤醒后桌面缩在左上角，可临时切至原生尺寸再自动切回。画面会短暂闪动。", "\n\nIf the desktop shrinks into a corner after wake, reset scaling. The screen will briefly switch to native size and back.") : "")
                    + t("\n\n仅在程序坞消失时重新启动程序坞。移除配置后，同型号屏幕的附加模式会在重启后失效，系统高分辨率支持保持开启。",
                        "\n\nRestart the Dock only if missing. Removing the configuration disables extra modes for this model after reboot and leaves system HiDPI enabled."))
            default:
                Text(t("此型号已有其他配置，XeControl 不会改写。","Another configuration exists for this model. XeControl will leave it untouched."))
            }
        }
        .alert(t("原生 HiDPI","Native HiDPI"),isPresented:$showResult) {
            Button(t("好","OK")) {}
        } message: { Text(message) }
    }
}

// The confirmation belongs to the mode transaction, never to the dashboard.
// A nonactivating panel works even when the last main window was closed.
@MainActor final class DisplayConfirmation: NSPanel {
    private final class Host: NSHostingView<DisplayConfirmationCard> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    private static var active: DisplayConfirmation?
    private var display: CGDirectDisplayID = kCGNullDirectDisplay

    override var canBecomeMain: Bool { false }
    // A nonactivating panel can still take keyboard focus from the foreground app.
    override var canBecomeKey: Bool { false }

    static func present(_ lang:Lang, on display: CGDirectDisplayID) {
        active?.dismiss()
        let panel = DisplayConfirmation(contentRect:NSRect(origin:.zero,size:DisplayConfirmationCard.size),
            styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
        panel.title = lang.t("显示预览","Display preview")
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.display = display
        panel.contentView = Host(rootView:DisplayConfirmationCard(lang:lang,panel:panel))
        panel.setContentSize(DisplayConfirmationCard.size)
        active = panel
        NotificationCenter.default.addObserver(panel, selector:#selector(reposition),
            name:NSApplication.didChangeScreenParametersNotification, object:nil)
        panel.reposition()
    }

    fileprivate func dismiss() {
        guard Self.active === self else { return }
        Self.active = nil
        NotificationCenter.default.removeObserver(self)
        orderOut(nil)
        contentView = nil
    }

    static func origin(in visible:NSRect, size:NSSize) -> NSPoint {
        NSPoint(x:visible.midX - size.width/2, y:max(visible.minY, visible.maxY - size.height - 24))
    }

    @objc fileprivate func reposition() {
        guard Self.active === self else { return }
        let source = CGDisplayMirrorsDisplay(display)
        let screens = NSScreen.screens
        func screen(_ id:CGDirectDisplayID) -> NSScreen? {
            screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
                    && !$0.visibleFrame.isEmpty
            }
        }
        let target = screen(source) ?? screen(display) ?? screen(CGMainDisplayID())
            ?? screens.first { !$0.visibleFrame.isEmpty }
        guard let visible = target?.visibleFrame else { return }
        setFrameOrigin(Self.origin(in:visible,size:frame.size))
        orderFrontRegardless()
    }

    fileprivate func answer(_ keep:Bool, lang:Lang) {
        guard Self.active === self else { return }
        let preview = DisplayPreview.shared
        guard !preview.busy else { return }
        if keep {
            preview.keep(lang)
            if preview.seconds == 0 && !preview.busy { dismiss() }
        } else {
            preview.revert(lang)
        }
    }
}

struct DisplayConfirmationCard: View {
    static let size = NSSize(width:384, height:142)
    let lang: Lang
    @ObservedObject var preview = DisplayPreview.shared
    weak var panel: DisplayConfirmation?
    @State private var cancelRequested = false

    var body: some View {
        let t = lang.t
        let idle = !preview.busy && preview.seconds == 0
        let status = preview.status.isEmpty ? t("正在切换显示模式…","Changing display mode…") : preview.status
        return Group {
            if let tx = preview.transaction, preview.seconds > 0 && !preview.busy {
                DisplayChoiceCard(lang:lang, size:tx.requested.label, hiDPI:tx.direct.isHiDPI,
                                  seconds:preview.seconds, message:preview.status) { keep in
                    panel?.answer(keep,lang:lang)
                }
            } else {
                VStack(spacing:12) {
                    HStack(spacing:12) {
                        if preview.busy {
                            ProgressView().controlSize(.small).frame(width:32)
                        } else {
                            Image(systemName:"display").font(.system(size:22)).foregroundStyle(XeUI.brand).frame(width:32)
                        }
                        Text(cancelRequested && preview.busy
                            ? t("核对完成后将自动还原…","Reverting after verification…") : status)
                            .font(.system(size:13,weight:.medium)).lineLimit(3)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if preview.busy {
                        Button(t("取消预览","Cancel preview")) {
                            if preview.busy { cancelRequested = true }
                            else if preview.seconds > 0 { panel?.answer(false,lang:lang) }
                        }
                        .buttonStyle(XeActionButton(primary:false,width:140))
                        .disabled(cancelRequested)
                    } else if idle {
                        HStack(spacing:10) {
                            Spacer()
                            if preview.transaction != nil {
                                Button(t("还原","Revert")) { panel?.answer(false,lang:lang) }
                                    .buttonStyle(XeActionButton(primary:false,width:88))
                            }
                            Button(t("关闭","Close"),action:{ panel?.dismiss() })
                                .buttonStyle(XeActionButton(primary:true,width:88))
                        }
                    }
                }
                .frame(width:344,height:102)
                .xeCardSurface(inset:20)
            }
        }
        .frame(width:Self.size.width,height:Self.size.height)
        .onChange(of:preview.busy) {
            guard !preview.busy else { return }
            panel?.reposition()
            guard cancelRequested else { return }
            cancelRequested = false
            if preview.seconds > 0 { panel?.answer(false,lang:lang) }
        }
        .task(id:idle) {
            guard idle else { return }
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            if preview.seconds == 0 && !preview.busy { panel?.dismiss() }
        }
    }
}

struct DisplayChoiceCard: View {
    let lang: Lang
    let size: String
    let hiDPI: Bool
    let seconds: Int
    let message: String
    let answer: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @XePalette private var scheme: ColorScheme

    var body: some View {
        let t = lang.t
        let accent = XeUI.shade(scheme,0x086bdd,0x71b2ff)
        return VStack(spacing:16) {
            HStack(spacing:12) {
                Image(systemName:"display").font(.system(size:21,weight:.medium))
                    .foregroundStyle(accent).frame(width:44,height:44)
                    .background(XeUI.sky(scheme),in:RoundedRectangle(cornerRadius:12,style:.continuous))
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:8) {
                        Text(size).font(.system(size:17,weight:.semibold)).monospacedDigit()
                        if hiDPI {
                            Text("HiDPI").font(.system(size:11,weight:.semibold)).foregroundStyle(accent)
                                .padding(.horizontal,6).padding(.vertical,2)
                                .background(XeUI.sky(scheme),in:RoundedRectangle(cornerRadius:5))
                        }
                    }
                    Text(message.isEmpty ? t("倒计时结束后自动还原","Reverts when the timer ends") : message)
                        .font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:0)
                ZStack {
                    Circle().stroke(XeUI.line(scheme),lineWidth:3)
                    Circle().trim(from:0,to:CGFloat(seconds)/15)
                        .stroke(accent,style:StrokeStyle(lineWidth:3,lineCap:.round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration:0.2),value:seconds)
                    Text("\(seconds)s").font(.system(size:12,weight:.semibold,design:.rounded))
                        .monospacedDigit().foregroundStyle(accent)
                }
                .frame(width:38,height:38).padding(.trailing,2)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(t("剩余 \(seconds) 秒","\(seconds) seconds remaining"))
            }.frame(height:54)
            HStack(spacing:10) {
                Button(t("立即还原","Revert now")) { answer(false) }
                    .buttonStyle(XeActionButton(primary:false,width:167))
                Button(t("保留","Keep")) { answer(true) }
                    .buttonStyle(XeActionButton(primary:true,width:167))
            }
        }
        .frame(width:344,height:102)
        .xeCardSurface(inset:20)
    }
}
