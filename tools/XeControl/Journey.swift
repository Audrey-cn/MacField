import SwiftUI
import AppKit
import Combine
import IOKit.pwr_mgt
import UniformTypeIdentifiers

enum PanelRoute: String, Identifiable {
    case guide, actions, lastSession, about, releaseNotes, engineering, media
    var id: String { rawValue }
}

struct NavigationTrail {
    private(set) var previous: [SectionTab] = []
    private(set) var next: [SectionTab] = []
    private(set) var current = SectionTab.overview
    init(startingAt tab:SectionTab = .overview) { current = tab }
    mutating func visit(_ item: SectionTab) {
        guard current != item else { return }
        previous = Array((previous + [current]).suffix(40))
        current = item
        next.removeAll()
    }
    mutating func restrict(to pages:[SectionTab]) {
        previous.removeAll { !pages.contains($0) }
        next.removeAll { !pages.contains($0) }
        if !pages.contains(current) { current = .overview }
        while previous.last == current { previous.removeLast() }
        while next.last == current { next.removeLast() }
    }
    mutating func back() {
        guard let target = previous.popLast() else { return }
        next.append(current)
        current = target
    }
    mutating func forward() {
        guard let target = next.popLast() else { return }
        previous.append(current)
        current = target
    }
}

extension Topic {
    var destination: SectionTab {
        switch self {
        case .resets, .hold, .firmware, .media: .overview
        case .heat, .power: .performance
        case .memory: .performance
        case .driver, .hfi: .workshop
        case .budget, .metal, .archive: .graphics
        case .wireless, .audio: .hub
        case .storage: .overview
        case .platform: .overview
        }
    }
    func instruction(_ l: Lang) -> String {
        switch self {
        case .resets where !XeHost.current.isIntel:
            l.t("保存工作后，在控制台核对 GPU 报告时间和应用状态。","Save your work. Check GPU report times and app activity in Console.")
        case .resets, .hold:
            l.t("保留报告，核对系统和随包组件。复查只读取状态，不会解除停测。","Keep the reports. Compare components. Rechecking never clears a hold.")
        case .audio:
            l.t("检查默认扬声器或耳机连接，在系统设置中选择可用的声音输出。","Check your speakers or headphones and select an available output in System Settings.")
        case .media:
            l.t("请核对安装包中的视频组件。缺少组件时先恢复完整应用。","Check the bundled video components. Restore the complete app if any are missing.")
        case .firmware:
            l.t("先核对固件和驱动版本。探针确认前保持停测。","Compare firmware and driver versions before any media tests.")
        case .heat:
            l.t("先暂停高负载任务。可在「电源与睡眠」为当前供电方式选择「低电量」，或在支持功耗上限的机型上选择「安静」。降温后再复查。",
                "Pause intensive work. In Power & Sleep, choose Low Power for the current power source or Quiet on Macs with power limits. Recheck after cooling.")
        case .power:
            l.t("在「电源与睡眠」查看当前供电方式和可用的电源选项。","Check the current power source and available options in Power & Sleep.")
        case .memory:
            l.t("观察共享内存和系统压力，减少并行任务后复查。","Check memory pressure, reduce concurrent work, then recheck.")
        case .driver:
            l.t("打开 EFI 副本，核对图形插件互斥与加载顺序。","Inspect an EFI copy for conflicting plug-ins and load order.")
        case .hfi:
            l.t("在配置副本中核对混合核支持和调度启动参数。","Verify hybrid support and scheduler flags in an EFI copy.")
        case .budget:
            l.t("比较启动配置、驱动读数和建议工作集。","Compare boot settings, driver budget and working set.")
        case .archive:
            l.t("区分着色器执行与归档复用。请保留旧文件，先核对驱动验证记录。","Shader execution and archive reuse are separate. Keep existing files and review driver evidence.")
        case .metal:
            l.t("确认默认 GPU 与驱动。功能声明仍需独立验证。","Check GPU and driver. Feature claims require separate tests.")
        case .wireless:
            l.t("开启无线局域网和蓝牙，再用另一台设备验证传输。","Turn on Wi-Fi and Bluetooth. Verify with another device.")
        case .storage:
            l.t("在「系统信息」的「NVMExpress」或「SATA」中核对磁盘型号和 TRIM 支持情况。","Check each drive model and TRIM support under NVMExpress or SATA in System Information.")
        case .platform:
            l.t("先确认平台和驱动适用性。","Confirm platform and driver compatibility.")
        }
    }
}

extension Finding {
    var needsReview: Bool { state == .attention || state == .issue || state == .unknown }
}

// Compare only stable checks. Disk ordinals are not stable identities across scans.
struct CheckChanges {
    let passed, added, unavailable, escalated, eased: [String]
    let storageReview: Bool
    init(_ old: Checkup, _ new: Checkup) {
        storageReview = (old.results + new.results).contains { $0.topic == .storage && $0.needsReview }
        let earlier = old.results.filter { $0.topic != .storage }
        let later = new.results.filter { $0.topic != .storage }
        var good = [String](), missing = [String](), higher = [String](), lower = [String]()
        for item in earlier where item.needsReview {
            let now = later.first { $0.topic == item.topic }
            if let now, now.state == .good { good.append(now.title) }
            else if now == nil || now?.state == .skipped || (now?.state == .unknown && item.state != .unknown) { missing.append(item.title) }
            else if let now, now.state.rawValue < item.state.rawValue { higher.append(now.title) }
            else if let now, item.state == .issue, now.state == .attention { lower.append(now.title) }
        }
        escalated = higher
        eased = lower
        passed = good
        unavailable = missing
        added = later.filter { item in
            item.needsReview && !earlier.contains { $0.topic == item.topic && $0.needsReview }
        }.map(\.title)
    }
    func text(_ l:Lang) -> String {
        var lines = [String]()
        if !escalated.isEmpty { lines.append(l.t("优先核对 ","Higher priority ") + escalated.joined(separator:" · ")) }
        if !eased.isEmpty { lines.append(l.t("已缓解，仍需关注 ","Lower severity, still pending ") + eased.joined(separator:" · ")) }
        if !passed.isEmpty { lines.append(l.t("本次通过 ","Passed now ") + passed.joined(separator:" · ")) }
        if !added.isEmpty { lines.append(l.t("新增待查 ","New concerns ") + added.joined(separator:" · ")) }
        if !unavailable.isEmpty { lines.append(l.t("缺少可比读数 ","No comparable reading for ") + unavailable.joined(separator:" · ")) }
        if storageReview { lines.append(l.t("磁盘逐项核对，未按序号比较","Verify drives separately. Disk order can change.")) }
        return lines.isEmpty ? l.t("待查项目无增减","Same items need review") : lines.joined(separator:"\n")
    }
}

struct FollowUpBar: View {
    @ObservedObject var center: ControlCenter
    let lang: Lang
    var body: some View {
        if let item = center.followUp, center.tab == center.route(item.topic.destination) {
            HStack(spacing:12) {
                Image(systemName:item.state.icon).foregroundStyle(item.state.color)
                VStack(alignment:.leading,spacing:3) {
                    Text(item.title).font(.headline)
                    Text(item.topic.instruction(lang)).fixedSize(horizontal:false,vertical:true)
                }
                Spacer()
                if center.tab != .diagnostics {
                    Button(lang.t("返回体检结果","Back to checkup")) { center.showResults() }
                }
                Button(lang.t("再次体检","Run checkup again")) {
                    center.refresh(lang,open:true,remember:true)
                }.buttonStyle(.borderedProminent).disabled(center.checking)
                Button { center.finishGuidance() } label: { Image(systemName:"xmark") }
                    .buttonStyle(.plain).accessibilityLabel(lang.t("结束指引","End guidance"))
            }.padding(14).background(.orange.opacity(0.09))
            Divider()
        }
    }
}

extension Checkup {
    func writeSummary(to url:URL) throws {
        try summary.write(to:url,atomically:true,encoding:.utf8)
    }
}

struct RecordingStatus: View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    let open: () -> Void
    var body: some View {
        if let start = history.start {
            Button(action:open) {
                HStack {
                    Image(systemName:history.paused ? "pause.circle.fill" : "record.circle").foregroundStyle(.red)
                    Text(history.paused ? lang.t("已暂停","Paused") : history.workload.name(lang))
                    Spacer()
                    Text(start,style:.timer).monospacedDigit()
                }.font(.callout)
            }.buttonStyle(.plain).help(lang.t("前往性能监控保存记录","Open Performance to save this recording"))
        }
    }
}

extension LoginStartup {
    static func showUpgradeNotes(_ store: UserDefaults) -> Bool {
        guard hasUnreadNotes(store) else { return false }
        // Establish the installed version without prompting for login on first use.
        guard store.string(forKey:"xe.releaseNotesSeen") != nil else {
            markRead(offered:false,store:store)
            return false
        }
        return true
    }
}

struct FirstUseHint: View {
    let lang: Lang
    @Binding var introduced: Bool

    var body: some View {
        if !introduced {
            HStack(alignment:.firstTextBaseline,spacing:12) {
                Label(lang.t("按 ⌘D 做只读体检，按 ⌘K 查看本机支持的功能。",
                             "Press ⌘D for a read-only checkup or ⌘K to see what this Mac supports."),
                      systemImage:"lightbulb")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button(lang.t("知道了","Got it")) { introduced = true }.buttonStyle(.link).fixedSize()
            }.font(.callout).padding(.horizontal,6)
        }
    }
}

struct MenuInvitation: View {
    let prompt: InvitationNotifications.Prompt
    let lang: Lang
    var ignore: (() -> Void)? = nil
    let answer: (Bool) -> Void

    var body: some View {
        let t = lang.t
        let detail = if prompt.requestToView {
            t("对方请求查看你的整个主屏幕。","They want to see your entire main display.")
        } else if prompt.extending {
            prompt.extensionDetail(lang)
        } else {
            t("接受后查看对方共享的画面。","View the content shared by the other Mac.")
        }
        VStack(alignment:.leading, spacing:6) {
            Label(prompt.name, systemImage:prompt.extending ? "display.2" : "rectangle.on.rectangle")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            HStack(spacing:8) {
                Spacer()
                InvitationButtons(lang:lang, confirmSharing:prompt.requestToView, ignore:ignore, answer:answer)
            }.padding(.top,2)
        }
        .padding(12)
        .background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:12))
        .padding(.horizontal,9).padding(.vertical,5).frame(width:346)
    }
}

private struct MenuCustomization: View {
    let lang: Lang
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(lang.t("监控指标","Metrics")).font(.headline)
            MenuReadoutEditor(lang:lang,inMenu:true)
            Divider()
            Text(lang.t("快捷操作","Quick actions")).font(.headline)
            ForEach(MenuOption.allCases,id:\.self) { option in
                MenuOptionRow(option,lang:lang)
            }
        }.padding(14).frame(width:346)
    }
}

// A monochrome silhouette of the two rails on the app icon. The upper
// slider doubles as the state indicator. Coordinates are in an 18 pt square.
enum XeMenuMark {
    static func draw(state: String?) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor.black.set()
        let track = NSBezierPath()
        track.lineWidth = 2.7
        track.lineCapStyle = .round
        func rail(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat) {
            track.move(to: NSPoint(x: x, y: y))
            track.line(to: NSPoint(x: a, y: b))
        }
        rail(3, 15, 6.15, 11.85)
        rail(11.85, 6.15, 15, 3)
        let mark = state == "bell.badge.fill" ? "bell.fill" : state
        if let mark, let symbol = NSImage(systemSymbolName: mark, accessibilityDescription: nil) {
            rail(3, 3, 9, 9)
            track.stroke()
            let box = NSRect(x: 9, y: 9, width: 9, height: 9)
            symbol.draw(in: box)
        } else {
            rail(3, 3, 15, 15)
            track.stroke()
            let dial = NSRect(x: 9.25, y: 9.25, width: 6.5, height: 6.5)
            NSBezierPath(ovalIn: dial).fill()
            NSBezierPath(ovalIn: dial.insetBy(dx: 1.75, dy: 1.75)).addClip()
            dial.fill(using: .clear)
        }
    }
}

@MainActor final class ExitReview: NSObject, NSApplicationDelegate, NSMenuDelegate {
    weak var center: ControlCenter?
    private var statusItem: NSStatusItem?
    private var readoutTimer: Timer?
    private var renderWatch: DispatchSourceFileSystemObject?
    private var openMainWindow: (() -> Void)?
    private var openSettingsWindow: (() -> Void)?
    private var sleepAssertionID: IOPMAssertionID = 0
    private var keepAwake = false
    struct ResolutionSelection {
        let screen: DisplayResolution.ScreenListing
        let row: DisplayResolution.ResolutionRow?
        let density: Bool
        let inventory: [DisplayResolution.ScreenListing]
    }

    private var windowCloseObserver: NSObjectProtocol?
    private var backgroundLogin=false
    private var interactiveLaunch = false
    private func presentReleaseNotesIfReady() {
        #if !XE_TEST
        guard interactiveLaunch, let center, center.panel == nil else { return }
        interactiveLaunch = false
        if LoginStartup.showUpgradeNotes(.standard) { center.panel = .releaseNotes }
        #endif
    }

    func applicationDidFinishLaunching(_ notification:Notification) {
        UserDefaults.standard.removeObject(forKey:"xe.keptVirtualDesktop.v1")
        ModeFavorites.migrate()
        #if XE_GUI
        renderWatch = RenderIncident.watch(GPUHistory.holdFile.deletingLastPathComponent()
            .appendingPathComponent("last-render-incident.json"))
        LAN.shared.openHub = { [weak self] in self?.handleOpenDisplay() }
        #if arch(x86_64)
        _ = DisplayPreview.shared // Observe real sleep even before the first window opens.
        #endif
        DisplayScenes.shared.watch { [weak self] in self?.handleOpenGraphics() }
        QuickDisplayActions.showGraphics = { [weak self] in self?.handleOpenGraphics() }
        DisplayHotKeys.shared.start()
        DisplayAutomation.shared.start()
        WhitePointState.shared.start()
        LanPresence.start()
        #endif
        let event = NSAppleEventManager.shared().currentAppleEvent
        interactiveLaunch = !LoginStartup.isLogin(event:event)
        presentReleaseNotesIfReady()
        backgroundLogin=LoginStartup.background(event:event)
        finishLoginIfReady()
    }

    // SwiftUI can install its window before or after didFinishLaunching.
    private func finishLoginIfReady() {
        guard backgroundLogin, statusItem != nil,openMainWindow != nil else { return }
        backgroundLogin=false
        Task { @MainActor [weak self] in
            guard self?.statusItem != nil else { return }
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func configureStatusBar(center: ControlCenter, openSettings: (() -> Void)? = nil,
                            openMain: @escaping () -> Void) {
        self.center = center
        self.openSettingsWindow = openSettings
        self.openMainWindow = openMain
        presentReleaseNotesIfReady()
        watchStatus(center.history)
        syncStatusBar()
        finishLoginIfReady()
        if windowCloseObserver == nil {
            windowCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let closing = note.object as? NSWindow else { return }
                Task { @MainActor [weak self] in
                    self?.handleWindowWillClose(closing)
                }
            }
        }
    }

    private func handleWindowWillClose(_ closing: NSWindow) {
        guard statusItem != nil, !closing.isVisible else { return }
        let remainingVisible = NSApp.windows.contains { win in
            win !== closing && win.isVisible && win.level == .normal && (win.canBecomeMain || win.canBecomeKey)
        }
        if !remainingVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        statusItem == nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { bringMainWindowFront() }
        interactiveLaunch=true
        presentReleaseNotesIfReady()
        return true
    }

    private var subscriptions = Set<AnyCancellable>()
    private var sampleSubscription: AnyCancellable?
    private var trackingMenu = false
    private struct Strip: Equatable {
        let state: String?
        let keys: [String]
        let label: String
        let scale: CGFloat
    }
    private var lastStrip: Strip?

    private func watchStatus(_ history: TrendHistory) {
        subscriptions.removeAll()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name).sink { [weak self, weak history] _ in
                Task { @MainActor in
                    switch name {
                    case NSWorkspace.willSleepNotification: history?.setSystemSleeping(true)
                    case NSWorkspace.didWakeNotification: history?.setSystemSleeping(false)
                    case NSWorkspace.screensDidSleepNotification: history?.setScreensAsleep(true)
                    case NSWorkspace.screensDidWakeNotification: history?.setScreensAsleep(false)
                    case NSWorkspace.sessionDidResignActiveNotification: history?.setSessionActive(false)
                    default: history?.setSessionActive(true)
                    }
                    self?.refreshButtonTitle()
                }
            }.store(in: &subscriptions)
        }
        history.$paused.map { _ in () }.merge(with: history.$start.map { _ in () })
            .sink { [weak self] in
                Task { @MainActor in self?.refreshButtonTitle() }
            }.store(in: &subscriptions)
        InvitationNotifications.shared.$prompt.dropFirst().sink { [weak self] _ in
            Task { @MainActor in
                self?.refreshButtonTitle()
                if self?.trackingMenu == true { self?.statusItem?.menu?.update() }
            }
        }.store(in: &subscriptions)
    }

    func syncStatusBar() {
        let store = UserDefaults.standard
        let show = (store.object(forKey: "xe.showMenuBar") as? Bool) ?? true
        let mode = SectionTab.readout(store.string(forKey: "xe.menuReadout") ?? "icon")
        center?.history.useMenuReading(show ? mode : "icon")
        sampleSubscription = nil
        if show {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
            if MenuReadoutPreferences.bar() != "icon" {
                sampleSubscription = center?.history.$samples.dropFirst().sink { [weak self] _ in
                    Task { @MainActor in self?.refreshButtonTitle() }
                }
            }
            refreshButtonTitle()
        } else if let item = statusItem {
            item.menu?.delegate = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            lastStrip = nil
            readoutTimer?.invalidate()
            readoutTimer = nil
        }
    }

    // Expire a stalled sample once. Icon-only and menu-only modes have no timer.
    private func expireSample(_ sample: Reading?) {
        guard let sample else {
            readoutTimer?.invalidate()
            readoutTimer = nil
            return
        }
        let deadline = sample.time.addingTimeInterval(3)
        if let timer = readoutTimer, timer.isValid {
            timer.fireDate = deadline
        } else {
            let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.refreshButtonTitle() }
            }
            RunLoop.main.add(timer, forMode: .common)
            readoutTimer = timer
        }
    }

    private func refreshButtonTitle() {
        guard let button = statusItem?.button, let center else { return }
        let history = center.history
        let mode = MenuReadoutPreferences.bar()
        let pending = InvitationNotifications.shared.prompt != nil
        let state: String? = pending ? "bell.badge.fill" :
            history.paused ? "pause.circle" : history.start != nil ? "record.circle" :
            keepAwake ? "cup.and.saucer.fill" : nil
        let now = Date()
        let keys = mode == "icon" ? [] : mode.split(separator: ",").map(String.init)
        let sample = !keys.isEmpty && !history.paused && history.samples.last?.current(at: now) == true
            ? history.samples.last : nil
        expireSample(sample)
        let lang = currentLang()
        let t = lang.t
        var descriptions = ["XeControl"]
        if pending { descriptions.append(t("收到投屏邀请","Screen invitation")) }
        if history.paused { descriptions.append(t("采样已暂停","Sampling paused")) }
        if history.start != nil { descriptions.append(t("正在记录","Recording")) }
        if keepAwake { descriptions.append(t("屏幕常亮","Display kept awake")) }
        let names = Dictionary(uniqueKeysWithValues: SectionTab.readouts(lang))
        for key in keys {
            let name = key == "net" ? t("下载","Download") :
                key == "gpu" ? GPUActivity.title(lang) : (names[key] ?? key)
            descriptions.append(name + " " + MenuReading.text(sample, mode:key, now:now))
        }
        let label = descriptions.joined(separator: ", ")
        let strip = Strip(state:state, keys:keys, label:label, scale:button.window?.backingScaleFactor ?? 1)
        guard strip != lastStrip else { return }
        lastStrip = strip
        button.title = ""
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.image = Self.readoutImage(keys:keys, state:state, sample:sample, now:now)
    }


    static func readoutImage(keys: [String], state: String?, sample: Reading?, now: Date) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        let prefix: CGFloat = 22
        let columns = keys.map { key -> (icon: NSImage?, value: NSAttributedString, width: CGFloat) in
            let symbol = key == "net" ? "arrow.down" : SectionTab.metricIcon(key)
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            let raw = MenuReading.text(sample, mode: key, now: now)
            let value = raw.replacingOccurrences(of: " MB/s", with: "M")
                .replacingOccurrences(of: " GiB", with: "G")
                .replacingOccurrences(of: " W", with: "W")
            let width: CGFloat = ["cpu", "temp"].contains(key) ? 33 : 44
            let text = NSAttributedString(string: value, attributes: attributes)
            return (icon, text, max(width, ceil(text.size().width)))
        }
        let width = max(18,prefix + columns.reduce(CGFloat.zero) { $0 + $1.width + 24 } - 9)
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            XeMenuMark.draw(state: state)
            var x = prefix
            for column in columns {
                column.icon?.draw(in: NSRect(x: x, y: 3, width: 12, height: 12))
                let textSize = column.value.size()
                let textWidth = ceil(textSize.width)
                column.value.draw(in: NSRect(x: x + 15 + floor((column.width - textWidth) / 2),
                                             y: floor((18 - textSize.height) / 2),
                                             width: textWidth, height: ceil(textSize.height)))
                x += column.width + 24
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func currentLang() -> Lang {
        Lang(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "") ?? Lang.systemDefault
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ symbol: String?, action: Selector? = nil,
                     key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if action != nil { item.target = self }
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.image?.isTemplate = true
        }
        menu.addItem(item)
        return item
    }

    private func submenu(_ menu: NSMenu, _ title: String, _ symbol: String, id: String) -> NSMenu {
        let item = add(menu, title, symbol)
        item.identifier = NSUserInterfaceItemIdentifier(id)
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        item.submenu = child
        return child
    }

    private func insertView<Content: View>(_ view: Content, id: String, in menu: NSMenu) {
        let item = NSMenuItem()
        let host = NSHostingView(rootView: view)
        host.setFrameSize(host.fittingSize)
        item.view = host
        item.identifier = NSUserInterfaceItemIdentifier(id)
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) { trackingMenu = true }

    func menuDidClose(_ menu: NSMenu) {
        trackingMenu = false
        // Do not retain a hidden SwiftUI timeline and its run-loop subscription.
        menu.items.first { $0.identifier?.rawValue == "metrics" }?.view = nil
        syncStatusBar()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.autoenablesItems = false
        menu.removeAllItems()
        guard let center else { return }
        let lang = currentLang()
        let t = lang.t
        if let prompt = InvitationNotifications.shared.prompt {
            insertView(MenuInvitation(prompt:prompt,lang:lang,ignore:{ [weak menu] in
                menu?.cancelTracking()
                InvitationNotifications.shared.ignore(prompt.id)
            }) { [weak menu] accept in
                menu?.cancelTracking()
                InvitationNotifications.shared.respond(to:prompt.id,accept:accept)
            }, id:"invitation", in:menu)
        }
        QuickDisplayMenu.append(to:menu,lang:lang)
        let dim = ScreenDimming.shared
        if MenuOption.brightness.enabled && !dim.desktops.isEmpty {
            let sliders = DimmingControls(state:dim,lang:lang,compact:true)
                .disabled(DisplayPreview.shared.sceneActive)
                .padding(.horizontal,14).padding(.vertical,7).frame(width:346)
            insertView(sliders, id:"brightness", in:menu)
        }
        if !dim.levels.isEmpty {
            add(menu, t("还原所有软件亮度", "Reset All Software Brightness"), "arrow.counterclockwise",
                action: #selector(clearDimming))
        }

        let showResolution = MenuOption.resolution.enabled || DisplayPreview.shared.blocked
        let showDensity = MenuOption.hidpi.enabled
        if showResolution || showDensity {
            let screens = DisplayPreview.shared.visibleScreens()
            if showResolution { addResolution(to: menu, screens: screens, lang: lang) }
            if showDensity { addDensity(to: menu, screens: screens, lang: lang) }
        }
        let scenes = DisplayScenes.shared
        if showResolution && !scenes.items.isEmpty {
            let list = submenu(menu,t("显示场景","Display Scenes"),"rectangle.on.rectangle",id:"scenes")
            if scenes.pending != nil {
                add(list,t("查看预览…","Review preview…"),"display",action:#selector(handleOpenGraphics))
                add(list,t("立即还原","Revert now"),"arrow.uturn.backward",action:#selector(revertScene)).isEnabled = !scenes.busy
            } else {
                for scene in scenes.items {
                    let entry = add(list,scene.name,nil,action:#selector(chooseScene(_:)))
                    entry.representedObject = scene.id
                    entry.isEnabled = !scenes.busy && !DisplayPreview.shared.blocked && !LAN.shared.busy
                }
            }
        }
        if MenuOption.hub.enabled || LAN.shared.busy || LanPresence.pending { addDisplays(to: menu, lang: lang) }
        if MenuOption.awake.enabled || keepAwake {
            let awake = add(menu, t("屏幕常亮", "Keep Display Awake"), "cup.and.saucer",
                            action: #selector(handleToggleKeepAwake))
            awake.state = keepAwake ? .on : .off
        }
        let metrics = SectionTab.readout(UserDefaults.standard.string(forKey:"xe.menuReadout") ?? "icon")
        if metrics != "icon" {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            insertView(MenuMetrics(history:center.history, selection:metrics) { [weak self, weak menu] in
                menu?.cancelTracking()
                self?.showWorkload()
            }, id:"metrics", in:menu)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let edit = submenu(menu,t("自定义菜单","Customize Menu"),"slider.horizontal.3",id:"customize")
        insertView(MenuCustomization(lang:lang), id:"editor", in:edit)
        if MenuOption.record.enabled || center.history.start != nil || center.history.paused {
            let records = submenu(menu, t("负载记录","Workload recording"), "record.circle", id:"record")
            let history = center.history
            if history.start == nil {
                for (index,kind) in Workload.allCases.enumerated() {
                    let item = add(records,kind.name(lang),nil,action:#selector(startRecording(_:)))
                    item.tag = index
                    item.isEnabled = !history.paused && !history.saveError
                }
            } else {
                add(records, t("返回正在记录的任务","Return to recording"), "waveform.path.ecg", action:#selector(showWorkload))
                add(records, t("结束并保存","Finish & Save"), "stop.circle", action:#selector(saveRecording))
                    .isEnabled = history.summary != nil && !history.saveError
            }
            records.addItem(.separator())
            add(records,history.paused ? t("继续采样","Resume sampling") : t("暂停采样","Pause sampling"),
                history.paused ? "play" : "pause",action:#selector(toggleSampling))
            if !history.records.isEmpty {
                add(records,t("查看上次诊断","Review Last Session"),"clock.arrow.circlepath",action:#selector(showLastSession))
            }
        }
        add(menu, t("打开 XeControl 控制中心", "Open XeControl Dashboard"), "rectangle.grid.2x2",
            action: #selector(handleOpenMain)).identifier = NSUserInterfaceItemIdentifier("dashboard")
        add(menu, t("设置…", "Settings…"), "gearshape", action: #selector(handleSettings), key: ",")
            .isEnabled = openSettingsWindow != nil
        menu.addItem(.separator())
        add(menu, t("退出 XeControl", "Quit XeControl"), "power", action: #selector(handleQuitApp), key: "q")
    }

    private func addDisplays(to parent: NSMenu, lang: Lang) {
        let t = lang.t
        let lan = LAN.shared
        let option = MenuOption.hub
        let menu = submenu(parent, option.name(lang), option.symbol, id: option.rawValue)
        if lan.busy {
            let title: String
            if lan.connected {
                title = lan.directAccess && !lan.stopDirectAfterSharing
                    ? t("结束投屏，保留直连", "End Session, Keep Direct Access")
                    : t("结束投屏", "End Display Session")
            }
            else if lan.outbound != nil { title = t("取消邀请", "Cancel Invitation") }
            else if lan.hosting { title = t("关闭直连", "Close Direct Connection") }
            else { title = t("取消连接", "Cancel Connection") }
            add(menu, title, "stop.circle", action: #selector(stopDisplay))
        } else if MenuOption.hub.enabled && !LanPresence.pending {
            addScreenTargets(lan.offerTargets, to: menu, lang: lang)
        }
        menu.addItem(.separator())
        add(menu, t("多端互联…", "Device Hub…"), "display.2",
            action: #selector(handleOpenDisplay))
    }

    func addScreenTargets(_ names: [String], to menu: NSMenu, lang: Lang) {
        let t = lang.t
        if names.isEmpty {
            add(menu, t("暂无可邀请的 Mac", "No Macs available"), nil).isEnabled = false
        }
        for name in names {
            let targetMenu = submenu(menu,name,"desktopcomputer",id:"peer")
            let target = add(targetMenu, t("镜像本机屏幕", "Mirror This Mac"), "rectangle.on.rectangle",
                             action: #selector(sendDisplay(_:)))
            target.representedObject = name
            target.tag = 1
        }
    }

    @objc private func stopDisplay() {
        let lan = LAN.shared
        guard lan.busy else { return }
        if lan.connected { lan.endSession() } else { lan.stop() }
    }

    @objc private func sendDisplay(_ sender: NSMenuItem) {
        guard sender.tag == 1, let name = sender.representedObject as? String else { return }
        LAN.shared.confirmSend(to: name, lang: currentLang())
    }

    private func displayName(_ screen: DisplayResolution.ScreenListing, lang: Lang) -> String {
        ScreenDimming.shared.desktops.first { $0.id == screen.id }?.name ?? lang.t("显示器", "Display")
    }

    private func addDensity(to menu: NSMenu, screens: [DisplayResolution.ScreenListing], lang: Lang) {
        let option = MenuOption.hidpi
        let title = option.name(lang)
        let t = lang.t
        guard !screens.isEmpty else {
            let item = add(menu, title, option.symbol)
            item.identifier = NSUserInterfaceItemIdentifier(option.rawValue)
            item.isEnabled = false
            item.toolTip = t("未检测到显示器", "No displays found")
            return
        }
        let multiple = screens.count > 1
        let panel = multiple ? submenu(menu, title, option.symbol, id: option.rawValue) : menu
        for (index, screen) in screens.enumerated() {
            let name = multiple ? "\(index + 1) · \(displayName(screen, lang: lang).prefix(22))" : title
            let toggle = add(panel, name, multiple ? nil : option.symbol, action: #selector(handleQuickResolution(_:)))
            toggle.identifier = NSUserInterfaceItemIdentifier(multiple ? "hidpi.\(screen.id)" : option.rawValue)
            let preview = DisplayPreview.shared
            if preview.busy {
                toggle.state = .mixed
                toggle.isEnabled = false
                toggle.toolTip = t("正在切换显示模式…","Switching display mode…")
                continue
            }
            let density = preview.density(on:screen)
            toggle.state = density ? .on : .off
            toggle.representedObject = ResolutionSelection(screen:screen,row:nil,density:density,inventory:screens)
            toggle.isEnabled = preview.densityAvailable(on:screen)
            toggle.toolTip = toggle.isEnabled ? t("让文字和图标更细腻，桌面大小不变","Sharper text and icons at the same desktop size")
                : t("当前尺寸只支持一种清晰度","Only one clarity setting at this size")
        }
    }

    private func addResolution(to menu: NSMenu, screens: [DisplayResolution.ScreenListing], lang: Lang) {
        let t = lang.t
        let preview = DisplayPreview.shared
        let option = MenuOption.resolution
        let root = submenu(menu, option.name(lang), option.symbol, id: option.rawValue)
        if preview.transaction != nil && !preview.busy {
            add(root,t("恢复原桌面","Restore previous desktop"),"arrow.uturn.backward",action:#selector(restoreDisplay))
        }
        for (index, screen) in screens.enumerated() {
            let title = "\(index + 1) · \(displayName(screen, lang:lang).prefix(22))"
            let panel = screens.count == 1 ? root : submenu(root,title,"display",id:"display.\(screen.id)")
            if preview.busy {
                add(panel,t("正在切换显示模式…","Switching display mode…"),nil).isEnabled = false
                continue
            }
            let current = screen.current?.size
            if #available(macOS 14.4, *) {
                panel.supermenu?.items.first { $0.submenu === panel }?.subtitle = current?.label
            }
            let favorites = preview.favoriteRows(on:screen)
            for row in favorites {
                let rate = row.choice.hz
                let label = row.size.label + " · " + row.kind(lang) + (row.hiDPI ? " · 2×" : " · 1×") + " · " + rate + " Hz"
                let item = add(panel,label,"star.fill",action:#selector(chooseFavorite(_:)))
                item.representedObject = ResolutionSelection(screen:screen,row:row,density:row.hiDPI,inventory:screens)
                item.state = preview.selected(row,on:screen) ? .on : .off
                item.isEnabled = preview.canChoose(on:screen) && item.state == .off
            }
            if !favorites.isEmpty { panel.addItem(.separator()) }
            let rows = preview.rows(on:screen)
            if !rows.contains(where:{ preview.selected($0,on:screen) }) {
                let message = current.map { $0.label + t(" · 当前"," · Current") } ?? t("当前模式不可用","Current mode unavailable")
                add(panel,message,nil).isEnabled=false
            }
            let hasNotch = screen.hasNotch
            for row in rows {
                let area = row.inset ? t("隐藏刘海","Hide notch") : t("显示刘海","Show notch")
                let label = row.size.label + "  ·  " + row.kind(lang) + (hasNotch ? " · " + area : "")
                let item = add(panel,label,nil,action:#selector(handleQuickResolution(_:)))
                item.toolTip = preview.resolutionHint(on:screen,lang:lang)
                item.representedObject = ResolutionSelection(screen:screen,row:row,density:preview.density(on:screen),inventory:screens)
                item.state = preview.selected(row,on:screen) ? .on : .off
                item.isEnabled = preview.canChoose(on:screen) && item.state == .off
            }
        }
        if !root.items.isEmpty { root.addItem(.separator()) }
        add(root, t("所有显示设置…", "All Display Settings…"), "slider.horizontal.3",
            action: #selector(handleOpenGraphics))
    }

    private func activate() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func bringMainWindowFront() {
        activate()
        openMainWindow?()
    }

    @objc private func clearDimming() { ScreenDimming.shared.resetAll() }

    @objc private func handleToggleKeepAwake() {
        if keepAwake {
            if sleepAssertionID != 0 {
                IOPMAssertionRelease(sleepAssertionID)
                sleepAssertionID = 0
            }
            keepAwake = false
        } else {
            var id: IOPMAssertionID = 0
            let rc = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "XeControl Keep Display Awake" as CFString,
                &id
            )
            if rc == kIOReturnSuccess {
                sleepAssertionID = id
                keepAwake = true
            }
        }
        refreshButtonTitle()
    }

    @objc private func restoreDisplay() {
        DisplayPreview.shared.revert(currentLang())
    }

    @objc private func chooseScene(_ sender:NSMenuItem) {
        guard sender.isEnabled, let id = sender.representedObject as? UUID,
              let scene = DisplayScenes.shared.items.first(where: { $0.id == id }) else { return }
        handleOpenGraphics()
        Task { await DisplayScenes.shared.preview(scene,layoutOnly:false,lang:currentLang()) }
    }

    @objc private func revertScene() {
        Task { await DisplayScenes.shared.revert(currentLang()) }
    }

    @objc private func chooseFavorite(_ sender:NSMenuItem) {
        guard sender.isEnabled, let value = sender.representedObject as? ResolutionSelection,
              let row = value.row, value.inventory == DisplayPreview.shared.visibleScreens() else { return }
        let lang = currentLang()
        DisplayPreview.shared.chooseFavorite(row,on:value.screen,lang:lang)
        DisplayConfirmation.present(lang,on:value.screen.id)
    }

    @objc private func handleQuickResolution(_ sender:NSMenuItem) {
        guard sender.isEnabled, let value = sender.representedObject as? ResolutionSelection else { return }
        let preview = DisplayPreview.shared
        let screen = value.screen
        guard preview.density(on:screen) == value.density && preview.canChoose(on:screen) else { return }
        let lang = currentLang()
        if let row = value.row {
            preview.choose(row,on:screen,inventory:value.inventory,lang:lang)
        } else {
            preview.setDensity(!value.density,on:screen,inventory:value.inventory,lang:lang)
        }
        DisplayConfirmation.present(lang,on:screen.id)
    }

    func applicationWillTerminate(_ notification: Notification) {
        WhitePointState.shared.stop()
        DisplayAutomation.shared.stop()
        DisplayHotKeys.shared.stop()
        QuickDisplayActions.showGraphics = {}
        renderWatch?.cancel()
        renderWatch = nil
        readoutTimer?.invalidate()
        subscriptions.removeAll()
        sampleSubscription = nil
        if let windowCloseObserver { NotificationCenter.default.removeObserver(windowCloseObserver) }
        if sleepAssertionID != 0 {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
        }
        keepAwake = false
    }

    @objc private func handleOpenMain() {
        bringMainWindowFront()
        interactiveLaunch=true
        presentReleaseNotesIfReady()
    }

    @objc private func handleOpenGraphics() {
        center?.tab = .graphics
        bringMainWindowFront()
    }

    @objc private func handleSettings() {
        guard let openSettingsWindow else { return }
        activate()
        openSettingsWindow()
    }

    @objc private func handleOpenDisplay() {
        center?.tab = .hub
        bringMainWindowFront()
    }

    @objc private func startRecording(_ item:NSMenuItem) {
        guard let history = center?.history, history.start == nil, !history.paused,
              !history.saveError, Workload.allCases.indices.contains(item.tag) else { return }
        history.begin(Workload.allCases[item.tag])
        refreshButtonTitle()
    }

    @objc private func saveRecording() {
        guard let history = center?.history, history.start != nil else { return }
        if !history.save() { showWorkload() }
        refreshButtonTitle()
    }

    @objc private func toggleSampling() {
        center?.history.paused.toggle()
        refreshButtonTitle()
    }

    @objc private func showWorkload() {
        center?.showingSettings = false
        center?.tab = .performance
        bringMainWindowFront()
    }

    @objc private func showLastSession() {
        bringMainWindowFront()
        center?.perform(.latest,currentLang())
    }

    @objc private func handleQuitApp() {
        NSApp.terminate(nil)
    }
    var mustWait: Bool { center?.power.busy == true || center?.maintenance.job != nil }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard let center else { return .terminateNow }
        let t = Lang(rawValue:UserDefaults.standard.string(forKey:"interfaceLanguage") ?? "")?.t ?? Lang.systemDefault.t
        var warnings = [String]()
        if center.history.start != nil {
            warnings.append(t("负载记录尚未保存。请在性能监控中保存。","Save your recording in Performance before leaving."))
        }
        if center.power.entry?.open == true {
            warnings.append(t("退出不会还原功耗。请在重启或凭证过期前核对功耗记录。","Quitting leaves power settings in place. Review the record before expiry or a system restart."))
        }
        if center.maintenance.job != nil {
            warnings.append(t("正在验证 EFI 临时副本，请等待清理完成，或在「离线 EFI 检查」取消验证。","Wait for cleanup or cancel verification in Offline EFI Check."))
        }
        if center.power.busy {
            warnings.append(t("正在等待电源操作完成。","A power change is still in progress."))
        }
        if !warnings.isEmpty {
            let dialog = NSAlert()
            dialog.messageText = t("退出 XeControl？","Quit XeControl?")
            dialog.informativeText = warnings.joined(separator:"\n")
            dialog.addButton(withTitle:t("继续使用","Keep working"))
            if !mustWait { dialog.addButton(withTitle:t("仍然退出","Quit anyway")) }
            guard dialog.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let preview = DisplayPreview.shared
        let scenes = DisplayScenes.shared
        guard !scenes.busy else { return .terminateCancel }
        if scenes.pending != nil {
            Task {
                await scenes.revert(currentLang())
                sender.reply(toApplicationShouldTerminate:true)
            }
            return .terminateLater
        }
        guard preview.blocked else { return .terminateNow }
        Task { @MainActor in
            let restored = await preview.finishPreview(currentLang())
            sender.reply(toApplicationShouldTerminate:restored)
        }
        return .terminateLater
    }
}
