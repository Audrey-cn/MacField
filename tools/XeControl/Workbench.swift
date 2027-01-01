import SwiftUI
import AppKit
import ServiceManagement

struct SessionPair {
    let run, reference: SessionSummary
    init?(_ run: SessionSummary, _ reference: SessionSummary) {
        guard run.id != reference.id, run.workload == reference.workload else { return nil }
        self.run = run
        self.reference = reference
    }
    var energyDelta: Double? {
        guard run.completeEnergy, reference.completeEnergy, let a = run.packageWh, let b = reference.packageWh else { return nil }
        return a - b
    }
    var timeDelta: Double? {
        guard run.gaps == 0, reference.gaps == 0, let a = run.activeSeconds, let b = reference.activeSeconds else { return nil }
        return a - b
    }
}

struct ComparisonSheet: View {
    let lang: Lang
    let selected: SessionSummary
    let records: [SessionSummary]
    @Environment(\.dismiss) private var dismiss
    @State private var choice: Date?
    @State private var copied = false
    private var alternatives: [SessionSummary] {
        records.filter { SessionPair(selected,$0) != nil }
    }
    private var baseline: SessionSummary? {
        alternatives.first { $0.id == choice } ?? alternatives.first { $0.id == selected.context?.baseline } ?? alternatives.first { $0.id < selected.id } ?? alternatives.first
    }
    private func timestamp(_ item:SessionSummary) -> String {
        item.id.formatted(date:.abbreviated,time:.standard)
    }
    private func number(_ value:Double?,_ places:Int,_ signed:Bool = false) -> String {
        guard let value else { return "—" }
        return String(format:signed ? "%+.*f" : "%.*f",places,value)
    }
    // The same rows feed the sheet and its TSV copy. The caller ledger can
    // overlap helper work and has independent coverage, so never infer gains.
    static func billingRows(_ current:AppBilling?,_ old:AppBilling?,_ lang:Lang) -> [[String]] {
        guard current != nil || old != nil else { return [] }
        func billed(_ value:AppBilling?) -> String {
            guard let value,value.coveredSeconds > 0 else { return "—" }
            return AppBilling.milliseconds(value.cpuSeconds)
        }
        func coverage(_ value:AppBilling?) -> String {
            value.map { AppBilling.duration($0.coveredSeconds,lang) } ?? "—"
        }
        return [
            [lang.t("代办 CPU · 毫秒","Billed CPU · ms"),billed(current),billed(old),"—"],
            [lang.t("代办覆盖","Billing coverage"),coverage(current),coverage(old),"—"],
            [lang.t("代办缺测次数","Billing gaps"),current.map { String($0.gaps) } ?? "—",old.map { String($0.gaps) } ?? "—","—"]
        ]
    }
    private var rows: [[String]] {
        let t = lang.t
        let comparison = baseline.flatMap { SessionPair(selected,$0) }
        func metric(_ name:String, _ key:KeyPath<SessionSummary,Double?>, _ places:Int, comparable:Bool = true) -> [String] {
            let current = selected[keyPath:key], old = baseline?[keyPath:key]
            var delta:Double?
            if comparable, let current, let old { delta = current - old }
            return [name,number(current,places),number(old,places),number(delta,places,true)]
        }
        func pressure(_ item:SessionSummary?) -> String {
            guard let item, item.knownPressure > 0 else { return "—" }
            return "\(item.elevated) / \(item.knownPressure)"
        }
        return [
            metric(t("有效采样 · 秒","Sampled · s"),\.activeSeconds,1,comparable:comparison?.timeDelta != nil),
            metric(t("封装能耗 · Wh","Package · Wh"),\.packageWh,5,comparable:comparison?.energyDelta != nil),
            metric(t("能耗覆盖 · 秒","Energy coverage · s"),\.energySeconds,1,comparable:false),
            metric(t("功耗峰值 · W","Peak power · W"),\.peakWatts,1),
            metric(t("温度峰值 · °C","Peak temp · °C"),\.peakTemp,1),
            metric(t("共享内存峰值 · MiB","Peak shared · MiB"),\.peakMiB,1),
            metric(t("平均 CPU · %","Mean CPU · %"),\.meanCPU,1),
            [t("压力升高采样","Elevated samples"),pressure(selected),pressure(baseline),"—"],
            [t("采样间断次数","Sampling gaps"),selected.gaps.map(String.init) ?? "—",baseline?.gaps.map(String.init) ?? "—","—"]
        ] + Self.billingRows(selected.appUsage?.billing,baseline?.appUsage?.billing,lang)
    }
    var body: some View {
        let t = lang.t
        let headers = [t("指标","Metric"),t("所选记录","Selected"),t("对照记录","Reference"),t("差值","Change")]
        let note = ReviewGate.check(selected,baseline).message(lang)+" "+t("原始差值为所选减去对照。封装能耗只累计有读数的区间，不含整机用电。记录有缺口时不比较总能耗。请核对输入和任务量是否相同。",
                     "Raw values, selected minus reference. Package energy covers measured intervals only, excluding other components. Energy differences require continuous readings. Compare identical work.")
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label(selected.workload.name(lang),systemImage:"chart.bar.xaxis").font(.title2.bold())
                Spacer()
                Text(timestamp(selected)).foregroundStyle(.secondary)
            }
            if let baseline {
                Picker(t("对照记录","Compare with"), selection:Binding(get:{baseline.id},set:{choice = $0; copied = false})) {
                    ForEach(alternatives) { item in Text(timestamp(item)).tag(item.id) }
                }.frame(maxWidth:355)
            } else {
                Text(t("再保存一次同类负载，就能在这里对比。","Save another session of this kind to compare.")).foregroundStyle(.secondary)
            }
            ScrollView {
                Grid(alignment:.trailing,horizontalSpacing:12,verticalSpacing:9) {
                    GridRow {
                        ForEach(headers.indices,id:\.self) { i in
                            Text(headers[i]).font(.callout.bold())
                                .frame(minWidth:i == 0 ? 160 : 84,alignment:i == 0 ? .leading : .trailing)
                        }
                    }
                    Divider()
                    let metrics = rows
                    ForEach(metrics.indices,id:\.self) { i in
                        let row = metrics[i]
                        GridRow {
                            Text(row[0]).gridColumnAlignment(.leading)
                            Text(row[1]).fontWeight(.semibold)
                            Text(row[2])
                            Text(row[3]).foregroundStyle(.secondary)
                        }
                    }
                }.monospacedDigit().padding(16).frame(maxWidth:.infinity)
                    .background(.background,in:RoundedRectangle(cornerRadius:12))
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    .padding(.top, 8)
            }.frame(maxHeight: 425)
            HStack {
                Button(copied ? t("已复制","Copied") : t("复制表格","Copy table")) {
                    let dates = [selected.workload.name(lang),timestamp(selected),baseline.map(timestamp) ?? "—",""]
                    copyToClipboard(([dates,headers]+rows).map { $0.joined(separator:"\t") }.joined(separator:"\n")+"\n"+note)
                    copied = true
                }
                Spacer()
                Button(t("完成","Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:660).onExitCommand { dismiss() }
    }
}

// Only whole-machine sleep arms the measurement. A display-only wake may not
// satisfy a previous cycle. Record notification delivery, never keyboard events.
struct WakeSequence {
    enum Signal { case sleep, wake, screenOn, screenOff }
    struct Sample: Identifiable {
        let id: Date
        var displayDelay: Double?
        var closed = false
        var screenFirst = false
    }
    private(set) var samples = [Sample]()
    private(set) var armed = false
    private var screenFirst = false
    private var wakeUptime:Double?
    mutating func receive(_ signal: Signal, now:Date, uptime:Double) {
        if let wakeUptime, uptime - wakeUptime > 60 || uptime < wakeUptime { close() }
        switch signal {
        case .sleep: close(); armed = true; screenFirst = false
        case .wake:
            guard armed else { return }
            armed = false
            samples.insert(Sample(id:now,closed:screenFirst,screenFirst:screenFirst),at:0)
            samples = Array(samples.prefix(12))
            wakeUptime = screenFirst ? nil : uptime
        case .screenOn:
            if armed { screenFirst = true }
            guard let wakeUptime, !samples.isEmpty else { return }
            samples[0].displayDelay = uptime - wakeUptime
            close()
        case .screenOff: screenFirst = false; close()
        }
    }
    private mutating func close() {
        if wakeUptime != nil, !samples.isEmpty { samples[0].closed = true }
        wakeUptime = nil
    }
}

@MainActor final class WakeMonitor: NSObject, ObservableObject {
    @Published private(set) var sequence = WakeSequence()
    let peripherals = PeripheralMonitor()
    private var observing = false
    func start() {
        guard !observing else { return }
        observing = true
        peripherals.refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidWakeNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self,selector:#selector(event(_:)),name:name,object:nil)
        }
    }
    func clear() { sequence = WakeSequence(); peripherals.clear() }
    @objc private func event(_ notification: Notification) {
        let signal: WakeSequence.Signal
        switch notification.name {
        case NSWorkspace.willSleepNotification: signal = .sleep; peripherals.sleep()
        case NSWorkspace.didWakeNotification: signal = .wake; peripherals.wake()
        case NSWorkspace.screensDidWakeNotification: signal = .screenOn
        case NSWorkspace.screensDidSleepNotification: signal = .screenOff
        default: return
        }
        sequence.receive(signal,now:Date(),uptime:ProcessInfo.processInfo.systemUptime)
    }
}

struct WakeSummary: View {
    let lang:Lang
    @ObservedObject var monitor:WakeMonitor
    @State private var history = false
    var body: some View {
        let t = lang.t
        if let last = monitor.sequence.samples.first {
            HStack(spacing:12) {
                Image(systemName:"moon.stars").foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:4) {
                    Text(t("最近唤醒","Last wake") + " · " + last.id.formatted(date:.abbreviated,time:.shortened))
                        .fontWeight(.medium)
                    WakeReadings(lang:lang,monitor:monitor.peripherals,sample:last)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(t("记录","History")) { history = true }
                    .popover(isPresented:$history) { WakePanel(lang:lang,monitor:monitor).padding().frame(width:475) }
            }.xeCardSurface(inset:16)
        }
    }
}
private struct WakeReadings: View {
    let lang:Lang
    @ObservedObject var monitor:PeripheralMonitor
    let sample:WakeSequence.Sample
    var body:some View {
        let t = lang.t
        let display = sample.displayDelay.map { String(format:t("显示器唤醒通知 %.1f 秒","Display wake notification in %.1f s"), $0) }
            ?? (sample.screenFirst ? t("先收到显示器唤醒通知","Display woke first") : t("尚无显示器唤醒通知","No display wake notification yet"))
        Text([display,summary].filter { !$0.isEmpty }.joined(separator:" · "))
    }
    private var summary:String {
        let t = lang.t
        guard let after = monitor.late else { return monitor.busy ? t("正在核对外设","Checking devices") : "" }
        switch after.compare(monitor.baseline) {
        case .same: return t("外设与睡前一致","Devices match before sleep")
        case .audioOffline: return t("音频输出未就绪","Audio unavailable")
        case .bluetoothFallback: return after.bluetoothHint(lang)
        case .outputChanged: return t("音频输出已切换","Audio output changed")
        case .changed: return t("外设或屏幕连接有变化","Device or display connections changed")
        case .missing: return t("缺少睡前对照","No pre-sleep comparison")
        }
    }
}

struct WakePanel: View {
    let lang: Lang
    @ObservedObject var monitor: WakeMonitor
    @State private var clear = false
    var body:some View {
        let t = lang.t
        let samples = monitor.sequence.samples
        Card(title:t("显示唤醒记录","Display wake history"), icon:"moon.stars", tint:.indigo) {
            if samples.isEmpty {
                Text(t("保持 XeControl 运行，下次睡眠后会自动记录显示器唤醒通知。","Keep XeControl running to log display notifications after the next sleep."))
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else {
                ForEach(samples) { sample in
                    let fallback = sample.screenFirst ? t("显示器先唤醒","Display woke first") :
                        t("尚未收到显示器唤醒通知","No display wake recorded")
                    LabeledContent(sample.id.formatted(date:.abbreviated,time:.standard),
                        value:sample.displayDelay.map { String(format:"%.0f ms",$0*1000) } ?? fallback)
                }.monospacedDigit()
                Text(t("从系统唤醒到收到显示器唤醒通知的间隔。实际亮屏时间可能不同。退出前保留最近 12 条。",
                       "Time between system and display wake notifications. Actual screen timing may differ. The last 12 entries are kept until quit."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(t("清除唤醒与外设记录…","Clear wake and device history…")) { clear = true }
                    .confirmationDialog(t("清除本次唤醒与外设记录？","Clear wake and device history?"),isPresented:$clear) {
                        Button(t("清除","Clear"),role:.destructive) { monitor.clear() }
                    }
            }
        }
    }
}

enum MenuOption: String, CaseIterable {
    case brightness, resolution, hidpi, hub, awake, record
    var symbol:String {
        switch self {
        case .brightness: "sun.max"
        case .awake: "cup.and.saucer"
        case .hub: "display.2"
        case .resolution: "display"
        case .hidpi: "text.magnifyingglass"
        case .record: "record.circle"
        }
    }
    private var storageKey:String { "xe.quick."+rawValue }
    // Copy the old combined preference once, before either toggle can change.
    private static let splitDisplayPreference:Void = {
        let store=UserDefaults.standard
        let target=MenuOption.hidpi.storageKey
        guard store.object(forKey:target)==nil else { return }
        let previous=store.object(forKey:MenuOption.resolution.storageKey) as? Bool
        store.set(previous ?? MenuOption.hidpi.initial,forKey:target)
    }()
    var key:String {
        if self == .resolution || self == .hidpi { _=Self.splitDisplayPreference }
        return storageKey
    }
    var initial:Bool { [.brightness,.resolution,.hidpi,.hub].contains(self) }
    var enabled:Bool { UserDefaults.standard.object(forKey:key) as? Bool ?? initial }
    func name(_ l:Lang)->String {
        switch self {
        case .hub: l.t("屏幕镜像","Screen Mirroring")
        case .awake: l.t("屏幕常亮","Keep display awake")
        case .resolution: l.t("分辨率","Resolution")
        case .hidpi: l.t("HiDPI 高清显示","HiDPI")
        case .brightness: l.t("亮度","Brightness")
        case .record: l.t("负载记录","Workload recording")
        }
    }
}

struct MenuOptionRow:View {
    let title,symbol:String
    @AppStorage private var enabled:Bool
    init(_ option:MenuOption,lang:Lang) {
        title = option.name(lang)
        symbol=option.symbol
        _enabled=AppStorage(wrappedValue:option.initial,option.key)
    }
    var body:some View {
        Toggle(isOn:$enabled) {
            HStack(spacing:7) {
                Image(systemName:symbol).frame(width:17).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title)
            }
        }.toggleStyle(.checkbox)
    }
}

@MainActor enum LoginStartup {
    enum Mode { case off, silent, window }
    static func mode(enabled:Bool,menu:Bool,silent:Bool) -> Mode {
        enabled ? (menu && silent ? .silent : .window) : .off
    }

    static func isLogin(event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication,
              let reason = event.paramDescriptor(forKeyword:keyAEPropData) else { return false }
        return reason.descriptorType == typeEnumerated && reason.enumCodeValue == keyAELaunchedAsLogInItem
    }

    static func background(event: NSAppleEventDescriptor?, store:UserDefaults = .standard) -> Bool {
        guard isLogin(event:event) else { return false }
        return mode(enabled:true,menu:store.object(forKey:"xe.showMenuBar") as? Bool ?? true,
                    silent:store.object(forKey:"xe.backgroundAtLogin") as? Bool ?? true) == .silent
    }
    static var offerVersion:String { XeRelease.version + "-" + String(XeRelease.build) }
    private static func alreadyShown(_ key:String, _ store:UserDefaults) -> Bool {
        guard let saved = store.string(forKey:key) else { return false }
        // A rebuild or a rollback must not interrupt work or re-offer login.
        let fields = saved.split(separator:"-",omittingEmptySubsequences:false)
        guard fields.count == 2, Int(fields[1]) != nil,
              fields[0].split(separator:".").compactMap({Int($0)}).count == 3 else { return false }
        return String(fields[0]).compare(XeRelease.version,options:.numeric) != .orderedAscending
    }
    static func hasUnreadNotes(_ store:UserDefaults = .standard) -> Bool {
        !alreadyShown("xe.releaseNotesSeen",store)
    }
    static func markRead(offered:Bool,store:UserDefaults = .standard) {
        if hasUnreadNotes(store) { store.set(offerVersion,forKey:"xe.releaseNotesSeen") }
        if offered { store.set(offerVersion,forKey:"xe.loginOfferShown") }
    }
    static func shouldOffer(status:String,store:UserDefaults = .standard) -> Bool {
        ["notRegistered","notFound","requiresApproval"].contains(status) &&
        !store.bool(forKey:"xe.skipLoginReminder") && !alreadyShown("xe.loginOfferShown",store)
    }
    static var statusName:String {
        switch SMAppService.mainApp.status {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered: "notRegistered"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }
}

struct ReleaseNotes: View {
    let lang:Lang
    @Environment(\.dismiss) private var dismiss
    @AppStorage("xe.skipLoginReminder") private var skip = false
    @State private var error = ""
    @State private var offer:Bool

    // Take a snapshot once. Marking the announcement as read or changing the
    // reminder preference must not remove controls while the user is reading.
    init(lang:Lang, offer:Bool = false) {
        self.lang=lang
        _offer=State(initialValue:offer)
    }

    private func item(_ symbol:String,_ title:String,_ body:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            PreferenceIcon(symbol:symbol)
            VStack(alignment:.leading,spacing:4) {
                Text(title).fontWeight(.semibold)
                Text(body).foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private func enable() {
        do {
            if !["requiresApproval","enabled"].contains(LoginStartup.statusName) {
                try SMAppService.mainApp.register()
            }
            switch LoginStartup.statusName {
            case "requiresApproval": SMAppService.openSystemSettingsLoginItems()
            case "enabled": break
            default:
                error=lang.t("请在系统设置中核对登录项。","Check Login Items in System Settings.")
                return
            }
            dismiss()
        } catch { self.error=error.localizedDescription }
    }

    var body:some View {
        let t=lang.t
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:12) {
                XeBadge(side:44)
                VStack(alignment:.leading,spacing:3) {
                    Text(t("更新公告","What’s new")).font(.system(size:21,weight:.semibold))
                    Text("XeControl \(XeRelease.version)  ·  \(XeRelease.build)").font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment:.leading,spacing:14) {
                item("display",t("逐屏管理","Display controls"),
                     t("按屏幕查看模式、亮度和场景。预览后 15 秒内未确认会自动还原。","Review modes, brightness and scenes per display. Unconfirmed previews revert after 15 seconds."))
                item("rectangle.on.rectangle",t("多端互联","Device Hub"),
                     t("在附近设备卡片选择镜像或扩展。Intel 设备处于停测保护时只能接收。","Mirror or extend from a nearby device card. Intel Macs with a testing hold can only receive."))
                item("doc.text",t("参与测试","Help test XeControl"),
                     t("现有功能全部免费。欢迎向 MacField 提交脱敏的硬件和日常使用反馈。","Existing features are free. Share redacted hardware observations and everyday feedback with MacField."))
            }.xeCardSurface(inset:16)
            if offer {
                Divider()
                item("power",t("开机自动启动 XeControl？","Open XeControl at login?"),
                     t("登录后即可使用已开启的快捷键。可在设置中选择静默启动。","Use enabled shortcuts after sign-in. You can choose Start silently in Settings."))
                if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
            }
            HStack {
                if offer {
                    Toggle(t("不再提醒自启动","Don’t ask about startup again"),isOn:$skip).toggleStyle(.checkbox)
                    Spacer()
                    Button(t("稍后","Later")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(LoginStartup.statusName == "requiresApproval" ? t("前往系统设置","Open System Settings") : t("开启自启动","Enable at login"), action:enable)
                        .buttonStyle(XePrimary(compact:true))
                } else {
                    Spacer()
                    Button(t("知道了","Done")) { dismiss() }.buttonStyle(XePrimary(compact:true)).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width:520)
        .onExitCommand { dismiss() }
        .onAppear {
            #if !XE_TEST
            LoginStartup.markRead(offered:offer)
            #endif
        }
    }
}

private struct LoginPreferences:View {
    let lang:Lang
    let menuEnabled:Bool
    @AppStorage("xe.backgroundAtLogin") private var background=true
    @State private var status=SMAppService.mainApp.status
    @State private var errorMessage=""
    @State private var updating=false
    private var enabled:Bool { status == .enabled }
    private var approval:Bool { status == .requiresApproval }

    private var launchMode: LoginStartup.Mode {
        LoginStartup.mode(enabled:enabled,menu:menuEnabled,silent:background)
    }
    private func select(_ mode:LoginStartup.Mode) {
        guard !updating, !approval, mode != launchMode else { return }
        if mode == .off { change(false); return }
        guard mode != .silent || menuEnabled else { return }
        if enabled { background = mode == .silent }
        else { change(true, silent:mode == .silent) }
    }
    private func refresh() {
        status=SMAppService.mainApp.status
    }
    private func change(_ on:Bool, silent:Bool = true) {
        guard !updating else { return }
        updating=true
        errorMessage=""
        Task { @MainActor in
            defer { updating=false }
            do {
                if on { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                refresh()
                if on && (enabled || approval) { background = silent }
                if (on && !enabled && !approval) || (!on && (enabled || approval)) {
                    errorMessage=lang.t("未能确认更改，请检查系统登录项。","Could not verify the change. Check Login Items.")
                }
            } catch {
                refresh()
                if on && (enabled || approval) { background = silent }
                if (on && !enabled && !approval) || (!on && (enabled || approval)) { errorMessage=error.localizedDescription }
            }
        }
    }
    var body:some View {
        let t=lang.t
        VStack(alignment:.leading,spacing:12) {
            if approval {
                HStack(spacing:12) {
                    PreferenceIcon(symbol:"power")
                    Text(t("开机自启动待批准","Open at login needs approval")).fontWeight(.semibold)
                    Spacer()
                    Button(t("取消申请","Cancel request")) { change(false) }.disabled(updating)
                    Button(t("登录项设置","Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
            } else {
                PreferenceSelection(title:t("开机自启动","Open at login"),selection:Binding(get:{launchMode},set:{ select($0) }),
                    options:[(.off,t("关闭","Off")),(.silent,t("静默启动","Start silently")),(.window,t("显示主窗口","Show window"))],
                    unavailable:menuEnabled ? nil : .silent) {
                    PreferenceIcon(symbol:"power")
                    Text(t("开机自启动","Open at login")).font(.system(size:13,weight:.semibold))
                    if updating { ProgressView().controlSize(.small) }
                }
                .disabled(updating)
                .help(menuEnabled ? t("静默启动时仅驻留菜单栏。手动打开应用仍会显示主窗口。","Start silently keeps the app in the menu bar. Launching manually still opens the window.")
                                  : t("请先开启菜单栏，再使用静默启动。","Turn on the menu bar to start silently."))
            }
            if !errorMessage.isEmpty {
                Button(t("登录项设置","Login Items")) { SMAppService.openSystemSettingsLoginItems() }
            }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.orange).font(.callout).textSelection(.enabled) }

        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if !updating { errorMessage="";refresh() }
        }
    }
}

enum MenuReadoutPreferences {
    enum Placement: Hashable { case off, menu, both }

    static func bar(_ store:UserDefaults = .standard, host:XeHost = .current) -> String {
        let menu = store.string(forKey:"xe.menuReadout") ?? "icon"
        return bar(menu, subset:store.string(forKey:"xe.menuBarReadout"),
                   panelOnly:store.bool(forKey:"xe.menuInPanel"), host:host)
    }

    static func bar(_ menu:String, subset:String?, panelOnly:Bool, host:XeHost) -> String {
        let selected = Set((subset ?? (panelOnly ? "icon" : menu)).split(separator:","))
        let keys = menu.split(separator:",").filter(selected.contains)
        return SectionTab.readout(keys.joined(separator:","),host:host)
    }

    static func order(_ menu:String, saved:String) -> [String] {
        let active = SectionTab.readout(menu,host:.intel).split(separator:",").map(String.init)
        let all = SectionTab.readouts(.en,host:.intel).map { $0.0 }
        let stored = SectionTab.readout(saved,host:.intel).split(separator:",").map(String.init)
        let visible = active.filter(all.contains)
        // A restored configuration takes precedence over a previous local order.
        let preferred = stored.filter(visible.contains) == visible ? stored : visible + stored
        var seen = Set<String>()
        return (preferred + all).filter { all.contains($0) && seen.insert($0).inserted }
    }

    private static func save(_ order:[String], menu:Set<String>, bar:Set<String>, store:UserDefaults) {
        func selected(_ keys:Set<String>) -> String {
            let result = order.filter(keys.contains)
            return result.isEmpty ? "icon" : result.joined(separator:",")
        }
        store.set(order.joined(separator:","),forKey:"xe.metricOrder")
        store.set(selected(bar),forKey:"xe.menuBarReadout")
        store.set(selected(menu),forKey:"xe.menuReadout")
    }

    static func move(_ key:String, by offset:Int, store:UserDefaults = .standard, host:XeHost = .current) {
        let menu = store.string(forKey:"xe.menuReadout") ?? "icon"
        var order = order(menu,saved:store.string(forKey:"xe.metricOrder") ?? "")
        let supported = SectionTab.readouts(.en,host:host).map { $0.0 }
        let slots = order.indices.filter { supported.contains(order[$0]) }
        var visible = slots.map { order[$0] }
        guard let start = visible.firstIndex(of:key) else { return }
        let target = start + max(-start,min(offset,visible.count - start - 1))
        guard start != target else { return }
        visible.remove(at:start)
        visible.insert(key,at:target)
        for (slot,value) in zip(slots,visible) { order[slot] = value }
        save(order,menu:Set(menu.components(separatedBy:",")),
             bar:Set(bar(store,host:.intel).components(separatedBy:",")),store:store)
    }

    static func set(_ key:String, to placement:Placement, store:UserDefaults = .standard, host:XeHost = .current) {
        guard SectionTab.readouts(.en,host:host).contains(where:{ $0.0 == key }) else { return }
        // Preserve Intel selections when editing on Apple silicon or under Rosetta.
        let menu = store.string(forKey:"xe.menuReadout") ?? "icon"
        let order = order(menu,saved:store.string(forKey:"xe.metricOrder") ?? "")
        var visible = Set(menu.components(separatedBy:","))
        var subset = Set(bar(store,host:.intel).components(separatedBy:","))
        visible.remove(key)
        subset.remove(key)
        if placement != .off { visible.insert(key) }
        if placement == .both { subset.insert(key) }
        save(order,menu:visible,bar:subset,store:store)
    }
}

struct MenuReadoutEditor: View {
    let lang:Lang
    var inMenu = false
    @AppStorage("xe.menuReadout") private var menu = "icon"
    @AppStorage("xe.menuBarReadout") private var subset:String?
    @AppStorage("xe.menuInPanel") private var panelOnly = false
    @AppStorage("xe.metricOrder") private var savedOrder = ""
    @GestureState private var dragOffset:CGFloat = 0
    @GestureState private var dragging:String?
    @State private var heights:[String:CGFloat] = [:]
    private var rowGap:CGFloat { inMenu ? 8 : 5 }

    var body:some View {
        let t = lang.t
        let bar = MenuReadoutPreferences.bar(menu,subset:subset,panelOnly:panelOnly,host:.current)
        let top = bar.split(separator:",")
        let visible = menu.split(separator:",")
        let titles = Dictionary(uniqueKeysWithValues:SectionTab.readouts(lang))
        let keys = MenuReadoutPreferences.order(menu,saved:savedOrder).filter { titles[$0] != nil }
        VStack(alignment:.leading,spacing:rowGap) {
            ForEach(keys,id:\.self) { key in
                let title = titles[key] ?? key
                let placement = Binding<MenuReadoutPreferences.Placement>(
                    get:{ top.contains(Substring(key)) ? .both : visible.contains(Substring(key)) ? .menu : .off },
                    set:{ MenuReadoutPreferences.set(key,to:$0) })
                Group {
                    if inMenu {
                        HStack(spacing:8) {
                            Image(systemName:SectionTab.metricIcon(key)).frame(width:18).foregroundStyle(.secondary)
                            Text(title)
                            Spacer(minLength:4)
                            Picker(title,selection:placement) {
                                Text(t("关","Off")).tag(MenuReadoutPreferences.Placement.off)
                                Text(t("仅菜单","Menu")).tag(MenuReadoutPreferences.Placement.menu)
                                Text(t("顶栏+菜单","Both")).tag(MenuReadoutPreferences.Placement.both)
                            }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                        }
                    } else {
                        PreferenceSelection(title:title,selection:placement,
                            options:[(.off,t("关闭","Off")),(.menu,t("仅菜单","Menu only")),(.both,t("顶栏和菜单","Bar and menu"))]) {
                            Image(systemName:"line.3.horizontal")
                                .foregroundStyle(.secondary).frame(width:16,height:29)
                                .contentShape(Rectangle())
                                .help(t("拖动或用上下方向键调整顺序","Drag or use Up and Down to reorder"))
                                .focusable()
                                .onMoveCommand { direction in
                                    if direction == .up { MenuReadoutPreferences.move(key,by:-1) }
                                    if direction == .down { MenuReadoutPreferences.move(key,by:1) }
                                }
                                .accessibilityLabel(t("调整顺序 ","Reorder ") + title)
                                .accessibilityAdjustableAction { direction in
                                    if direction == .increment { MenuReadoutPreferences.move(key,by:1) }
                                    if direction == .decrement { MenuReadoutPreferences.move(key,by:-1) }
                                }
                                .gesture(DragGesture(coordinateSpace:.global)
                                    .updating($dragging) { _,state,_ in state = key }
                                    .updating($dragOffset) { value,state,_ in state = value.translation.height }
                                    .onEnded { value in
                                        let stride = (heights[key] ?? 32) + rowGap
                                        let steps = Int((value.translation.height / stride).rounded())
                                        MenuReadoutPreferences.move(key,by:steps)
                                    })
                            Image(systemName:SectionTab.metricIcon(key)).frame(width:16)
                                .foregroundStyle(placement.wrappedValue == .off ? Color.secondary : Color.accentColor)
                                .accessibilityHidden(true)
                            Text(title).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
                .onGeometryChange(for:CGFloat.self,of:{ $0.size.height }) { height in
                    if !inMenu { heights[key] = height }
                }
                .background {
                    if dragging == key {
                        RoundedRectangle(cornerRadius:9).fill(Color.accentColor.opacity(0.14)).padding(-3)
                    }
                }
                .offset(y:dragging == key ? dragOffset : 0)
                .zIndex(dragging == key ? 1 : 0)
            }
            Text(bar == "icon" ? t("顶栏仅显示芯片图标。","The bar shows only the chip icon.")
                 : t("顶栏已选 \(top.count) 项。","\(top.count) metrics in the bar."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
    }
}

private struct SegmentButtonStyle:ButtonStyle {
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration:Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:6,style:.continuous)
        configuration.label
            .foregroundStyle(selected ? XeUI.accentInk(scheme) : Color.primary)
            .background {
                if selected {
                    shape.fill(XeUI.card(scheme))
                        .shadow(color:.black.opacity(scheme == .dark ? 0.32 : 0.12),radius:1,y:1)
                        .overlay(shape.strokeBorder(XeUI.accentInk(scheme).opacity(contrast == .increased ? 0.85 : 0.23)))
                }
            }
            .modifier(XePressFeedback(pressed:configuration.isPressed,radius:6))
            .opacity(enabled ? 1 : 0.45)
    }
}

// Keep the three-column alignment while allowing either side to wrap.
private struct PreferenceRow: Layout {
    private func widths(_ width:CGFloat) -> (CGFloat,CGFloat) {
        let label = max(0,min((width-12)*0.4,max(150,(width-24)/3)))
        return (label,max(0,width-label-12))
    }

    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        let width = proposal.width ?? max(subviews[0].sizeThatFits(.unspecified).width * 3 + 24,
                                         subviews[1].sizeThatFits(.unspecified).width * 1.5 + 18)
        let (label,options) = widths(width)
        let first = subviews[0].sizeThatFits(.init(width:label,height:nil))
        let second = subviews[1].sizeThatFits(.init(width:options,height:nil))
        return CGSize(width:width,height:max(first.height,second.height))
    }

    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        let (label,options) = widths(bounds.width)
        subviews[0].place(at:CGPoint(x:bounds.minX,y:bounds.midY),anchor:.leading,
                          proposal:.init(width:label,height:bounds.height))
        subviews[1].place(at:CGPoint(x:bounds.maxX,y:bounds.midY),anchor:.trailing,
                          proposal:.init(width:options,height:bounds.height))
    }
}

private struct PreferenceSelection<Value:Hashable,Label:View>:View {
    let title:String
    @Binding var selection:Value
    let options:[(Value,String)]
    var unavailable:Value? = nil
    @ViewBuilder let label:Label
    @Environment(\.colorScheme) private var scheme

    var body:some View {
        PreferenceRow {
            HStack(spacing:12) { label }
                .frame(maxWidth:.infinity,alignment:.leading)
            HStack(spacing:2) {
                ForEach(options,id:\.0) { value,name in
                    let selected = selection == value
                    Button { selection = value } label: {
                        Text(name).multilineTextAlignment(.center)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .fixedSize(horizontal:false,vertical:true)
                            .padding(.horizontal,3)
                            .frame(minWidth:0,maxWidth:.infinity,minHeight:26,maxHeight:.infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SegmentButtonStyle(selected:selected)).disabled(value == unavailable)
                    .accessibilityLabel(title + " · " + name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(XeUI.shade(scheme,0xedf0f5,0x191d24),in:RoundedRectangle(cornerRadius:8))
            .accessibilityElement(children:.contain)
        }
    }
}

struct PreferenceIcon:View {
    let symbol:String
    var body:some View {
        Image(systemName:symbol).font(.system(size:14,weight:.semibold))
            .foregroundStyle(.white).frame(width:28,height:28)
            .background(Color(red:0.055,green:0.40,blue:0.84).gradient,
                        in:RoundedRectangle(cornerRadius:7,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:7,style:.continuous).strokeBorder(.white.opacity(0.16)))
            .accessibilityHidden(true)
    }
}

struct PreferencesPane: View {
    @Binding var lang:Lang
    var embedded=false
    let center:ControlCenter
    @ObservedObject private var notices = InvitationNotifications.shared
    @AppStorage("xe.appearance") private var appearance="light"
    @AppStorage("xe.launchPage") private var launch = SectionTab.overview.rawValue
    @AppStorage("introComplete2") private var introduced = false
    @AppStorage("xe.span") private var range = 60
    @AppStorage("xe.showMenuBar") private var showMenuBar = true
    @AppStorage("xe.engineeringMode") private var engineeringMode = XeMode.defaultEngineering
    private var tabs: [SectionTab] { SectionTab.visible(engineering: engineeringMode) }

    private func columns(_ count:Int) -> [GridItem] {
        Array(repeating:GridItem(.flexible(),spacing:12,alignment:.leading),count:count)
    }
    private func preference<V:View>(_ icon:String,_ title:String,@ViewBuilder content:(String)->V)->some View {
        HStack(spacing:12) {
            PreferenceIcon(symbol:icon)
            Text(title).fontWeight(.medium)
            Spacer()
            content(title)
        }
    }
    private func validateSelections() {
        if !tabs.contains(where: { $0.rawValue == launch }) { launch = SectionTab.overview.rawValue }
        if range == 180 { range = 300 }
    }

    private var notificationText:String {
        let t=lang.t
        switch notices.status {
        case .checking: return t("正在读取通知设置…","Checking permission…")
        case .requesting: return t("请在系统提示中选择是否允许通知。","Respond to the system prompt.")
        case .undetermined: return t("允许后可在通知中接受或拒绝邀请。","Respond to invitations from notifications.")
        case .enabled: return t("可在通知中接受或拒绝，也可在 90 秒内回到应用处理。","Respond from the notification or in XeControl within 90 seconds.")
        case .denied: return t("通知已关闭。请允许 XeControl 显示横幅或提醒。","Allow banners or alerts for XeControl.")
        case .unavailable: return t("请在系统设置中检查通知权限。","Check notification permissions in System Settings.")
        }
    }

    var body:some View {
        let t = lang.t
        XePage {
            VStack(alignment:.leading,spacing:14) {
                LoginPreferences(lang:lang,menuEnabled:showMenuBar)
                Divider()
                Button(t("版本说明","Release notes")) { center.panel = .releaseNotes }
                Divider()
                HStack(spacing:12) {
                    PreferenceIcon(symbol:"bell")
                    Text(t("屏幕邀请通知","Screen invitations")).font(.system(size:13,weight:.semibold)).fixedSize()
                    Text(notificationText).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    if notices.status == .undetermined {
                        Button(t("允许通知…","Allow notifications…")) { notices.request() }
                    } else if notices.status != .requesting && notices.status != .checking {
                        Button(t("通知设置","Notifications")) { notices.openSettings() }
                            .help(t("未收到横幅时，请检查通知样式和专注模式。","Check the alert style and Focus if banners are missing."))
                    }
                }.onAppear { notices.start() }
            }.xeCardSurface()
            XePair(leading:640,trailing:480,equalHeight:true) {
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Image(systemName:"menubar.rectangle").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        Text(t("菜单栏","Menu bar")).font(.system(size:16,weight:.semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Toggle(t("显示菜单栏图标","Show menu bar icon"),isOn:$showMenuBar).labelsHidden().toggleStyle(.switch)
                    }
                    Divider()
                    MenuReadoutEditor(lang:lang).disabled(!showMenuBar)
                    Divider()
                    Text(t("快捷操作","Quick actions")).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns:columns(3),spacing:8) {
                        ForEach(MenuOption.allCases,id:\.self) { option in MenuOptionRow(option,lang:lang) }
                    }.disabled(!showMenuBar)
                }.frame(maxHeight:.infinity,alignment:.top).xeCardSurface()
                VStack(alignment:.leading,spacing:15) {
                    PreferenceSelection(title:t("外观","Appearance"),selection:$appearance,
                                        options:[("light",t("浅色","Light")),("dark",t("深色","Dark")),("system",t("跟随系统","System"))]) {
                        PreferenceIcon(symbol:"circle.lefthalf.filled")
                        Text(t("外观","Appearance")).font(.system(size:16,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    }.frame(maxHeight:.infinity)
                    Divider()
                    preference("globe",t("界面语言","Language")) { title in
                        Picker(title,selection:$lang) {
                            ForEach(Lang.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().fixedSize().frame(width:184,alignment:.trailing)
                    }.frame(maxHeight:.infinity)
                    Divider()
                    preference("macwindow",t("默认首页","Start page")) { title in
                        Picker(title,selection:$launch) {
                            ForEach(tabs) { Text($0.name(lang)).tag($0.rawValue) }
                        }.labelsHidden().fixedSize().frame(width:184,alignment:.trailing)
                    }.frame(maxHeight:.infinity)
                    Divider()
                    preference("waveform.path.ecg",t("默认曲线范围","Initial chart range")) { title in
                        Picker(title,selection:$range) {
                            ForEach([60,300,900],id:\.self) { seconds in
                                Text("\(seconds/60) " + t("分钟","min")).tag(seconds)
                            }
                        }.labelsHidden().fixedSize().frame(width:184,alignment:.trailing)
                    }.frame(maxHeight:.infinity)
                    Divider()
                    preference("lightbulb",t("在概览显示入门指引","Show tips in Overview")) { title in
                        Toggle(title,isOn:Binding(get:{!introduced},set:{introduced = !$0})).toggleStyle(.switch).labelsHidden()
                    }.frame(maxHeight:.infinity)
                }.frame(maxHeight:.infinity,alignment:.top).xeCardSurface()
            }
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    PreferenceIcon(symbol:"keyboard")
                    Text(t("快捷键","Shortcuts")).font(.headline).accessibilityAddTraits(.isHeader)
                }
                DisclosureGroup(t("显示快捷键与自动化", "Display shortcuts and automation")) {
                    VStack(alignment: .leading, spacing: 12) {
                        DisplayHotKeySettings(lang:lang)
                        if showMenuBar {
                            Divider()
                            QuickDisplayMenuSettings(lang:lang)
                        }
                        Divider()
                        DisplayAutomationSettings(lang:lang)
                    }.padding(.top, 8)
                }
                LabeledContent(t("切换页面","Switch pages"),value:tabs.count > 10 ? "⌘1 – ⌘9, ⌘0, ⌥⌘1" : tabs.count == 10 ? "⌘1 – ⌘9, ⌘0" : "⌘1 – ⌘\(tabs.count)")
                LabeledContent(t("展开高级工具","Toggle advanced tools"),value:"⌘⌥E")
                LabeledContent(t("本机能力","Features"),value:"⌘K")
                LabeledContent(t("查找操作","Find actions"),value:"⌘J")
                LabeledContent(t("一键体检","Check now"),value:"⌘D")
                LabeledContent(t("后退与前进","Back and forward"),value:"⌘[   ⌘]")
            }.xeCardSurface()
        }.padding(.top,embedded ? 0 : 20).frame(width:embedded ? nil : 660,height:embedded ? nil : 680)
        .preferredColorScheme(appearance=="system" ? nil : appearance=="dark" ? .dark : .light)
        .onAppear { validateSelections() }
        .onChange(of: engineeringMode) { _, _ in validateSelections() }
        .onChange(of: launch) { _, _ in validateSelections() }
    }
}

enum MenuReading {
    static func text(_ latest:Reading?,mode:String,now:Date) -> String {
        guard let latest, latest.current(at:now) else { return "—" }
        if mode.contains(",") {
            return mode.split(separator:",").map { key in
                let label=["memory":"RAM","net":"↓","watts":"","temp":""][String(key)] ?? key.uppercased()
                return label+Self.text(latest,mode:String(key),now:now)
            }.joined(separator:"  ")
        }
        switch mode {
        case "cpu": return latest.cpu.map { String(format:"%.0f%%",$0) } ?? "—"
        case "gpu": return latest.gpuUsage.map { String(format: $0 > 0 && $0 < 10 ? "%.1f%%" : "%.0f%%",$0) } ?? "—"
        case "watts": return latest.watts.map { String(format:"%.1f W",$0) } ?? "—"
        case "temp": return latest.temperature.map { String(format:"%.0f°C",$0) } ?? "—"
        case "memory","ram": return latest.ramUsedGiB.map { String(format:"%.1f GiB",$0) } ?? "—"
        case "net": return latest.downMBps.map { String(format:"%.1f MB/s",$0) } ?? "—"
        default: return "—"
        }
    }
}
