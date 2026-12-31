import SwiftUI
import AppKit
import QuartzCore

@MainActor final class DeviceSession: ObservableObject {
    @Published private(set) var snapshot: DeviceCheck?
    @Published private(set) var refreshing = false
    @Published private(set) var checking = false
    @Published private(set) var result: StorageReadback?
    @Published private(set) var failure: StorageReadback.Failure?
    @Published private(set) var changes = 0
    let timing = DisplaySampler()
    private var previous: [ScreenMode]?
    private var pending = false

    func refresh() {
        guard !refreshing else { pending = true; return }
        refreshing = true
        Task {
            let next = await Task.detached(priority:.utility) { DeviceCheck.capture() }.value
            if let modes = next.displays {
                if let previous, previous != modes { changes += 1 }
                previous = modes
            }
            snapshot = next
            refreshing = false
            if pending { pending = false; refresh() }
        }
    }

    func verify() {
        guard !checking else { return }
        checking = true
        result = nil
        failure = nil
        Task {
            do { result = try await Task.detached(priority:.userInitiated) { try StorageReadback.run() }.value }
            catch { failure = (error as? StorageReadback.Failure) ?? .read }
            checking = false
            refresh()
        }
    }
}

struct EngineeringTests: View {
    let lang: Lang
    @ObservedObject var center: ControlCenter
    @StateObject private var activity = BenchActivity()
    @State private var media: Bool
    @State private var closing = false

    init(lang: Lang, center: ControlCenter, media: Bool = false) {
        self.lang = lang
        self.center = center
        _media = State(initialValue: media && XeHost.current.isIntel)
    }

    var body: some View {
        let t = lang.t
        VStack(spacing: 14) {
            HStack {
                Text(t("深度工程测试","Engineering tests")).font(.title2.bold())
                Spacer()
                if XeHost.current.isIntel {
                    Picker(t("测试类型","Test type"), selection: $media) {
                        Text(t("设备检查","Device checks")).tag(false)
                        Text(t("视频测试","Video tests")).tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    .disabled(activity.running)
                }
                Spacer()
                Button(closing ? t("正在停止…","Stopping…") : t("完成","Done")) {
                    if activity.running {
                        closing = true
                        activity.stop()
                    } else {
                        center.panel = nil
                    }
                }
                .disabled(closing).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 22)
            Text(t("打开时只读取设备状态。采样、写入临时文件或视频测试都需手动开始。",
                   "Opening this panel only reads device status. Start each test separately."))
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,22)
            if media {
                BenchTab(lang:lang,lastTimeout:$center.mediaTimeout,activity:activity)
            } else {
                DeviceCheckView(lang:lang,session:center.devices,wake:center.wake)
            }
        }
        .padding(.top, 18)
        .frame(width: 870, height: 620)
        .interactiveDismissDisabled(activity.running)
        .onChange(of: activity.running) { _, running in
            if !running && closing { center.panel = nil }
        }
    }
}

struct DeviceCheckView: View {
    let lang: Lang
    @ObservedObject var session: DeviceSession
    @ObservedObject var wake: WakeMonitor
    let go: ((SectionTab) -> Void)?

    init(lang: Lang, session: DeviceSession, wake: WakeMonitor, go: ((SectionTab) -> Void)? = nil) {
        self.lang = lang
        self.session = session
        self.wake = wake
        self.go = go
    }
    @State private var confirm = false
    @State private var copied = false
    private enum Check { case displays, storage, sleep }
    @State private var selected = Check.displays

    var body: some View {
        let t = lang.t
        XePage {
                HStack {
                    Picker(t("检查项目","Check"),selection:$selected) {
                        Text(t("显示器","Displays")).tag(Check.displays)
                        Text(t("启动盘","Startup disk")).tag(Check.storage)
                        Text(t("睡眠与唤醒","Sleep and wake")).tag(Check.sleep)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if let value = session.snapshot {
                        Label(value.captured.formatted(date:.omitted,time:.standard),systemImage:"clock")
                            .monospacedDigit().foregroundStyle(.secondary)
                        Button(copied ? t("已复制","Copied") : t("复制摘要","Copy summary")) {
                            if let text = try? deviceJSON(value) { copyToClipboard(text); copied = true }
                        }.help(t("只包含时间、显示模式、磁盘类型与容量、睡醒计数。","Includes time, modes, storage type and capacity, and sleep counters only."))
                    }
                    if session.refreshing { ProgressView().controlSize(.small) }
                    if !session.refreshing && (session.snapshot?.displays == nil || session.snapshot?.volume == nil || session.snapshot?.boot == nil) {
                        Button(t("重试","Retry")) { session.refresh() }
                    }
                }
                switch selected {
                case .displays: displays
                case .storage: storage
                case .sleep: sleep
                }
        }
        .onAppear { session.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in session.refresh() }
        .onDisappear { session.timing.cancel() }
        .onChange(of:selected) { session.timing.cancel() }
        .onChange(of:session.snapshot?.captured) { copied = false }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)) { _ in session.timing.cancel(); session.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)) { _ in session.timing.cancel(); session.refresh() }
    }

    private func reading(_ label: String, _ value: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size:16,weight:.semibold,design:.rounded))
                .monospacedDigit().fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }

    private var displays: some View {
        let t = lang.t
        return Card(title:t("显示模式","Display modes"),
                    subtitle:t("系统报告的渲染尺寸、刷新率和镜像关系。","Reported render size, refresh rate and mirroring."),
                    icon:"display",tint:.blue) {
            if let modes = session.snapshot?.displays, !modes.isEmpty {
                ForEach(modes.indices,id:\.self) { i in
                    let m = modes[i]
                    let name = m.main ? t("主显示器","Main display") : t("显示器 ","Display ") + String(i+1)
                    let role = switch m.role {
                    case .independent: t("独立","Independent")
                    case .source: t("镜像源","Mirror source")
                    case .follower: t("镜像副屏","Mirror destination")
                    case .unresolved: t("未激活或镜像关系待确认","Inactive or unresolved mirroring")
                    }
                    if i > 0 { Divider() }
                    HStack {
                        Text(name).font(.headline)
                        Spacer()
                        Text(role).font(.callout).foregroundStyle(.secondary)
                        if let hidpi = m.highDensity {
                            Text(hidpi ? t("HiDPI 已启用","HiDPI on") : t("HiDPI 未启用","HiDPI off"))
                                .font(.callout.weight(.medium)).padding(.horizontal,8).padding(.vertical,4)
                                .background(Color.secondary.opacity(0.10),in:Capsule())
                        } else {
                            Text(t("HiDPI 未知","HiDPI unknown")).foregroundStyle(.secondary)
                        }
                    }
                    if let w = m.width, let h = m.height, let pw = m.pixelWidth, let ph = m.pixelHeight {
                        HStack(spacing:16) {
                            reading(t("渲染像素","Render pixels"),"\(pw) × \(ph) px")
                            Divider()
                            reading(t("界面尺寸","Logical size"),"\(w) × \(h) pt")
                            Divider()
                            reading(t("刷新率","Refresh rate"),m.hertz.map {
                                $0.formatted(.number.precision(.fractionLength(0...2))) + " Hz"
                            } ?? t("未知","Unknown"))
                        }.fixedSize(horizontal:false,vertical:true).padding(14)
                            .background(XeUI.brand.opacity(0.06),in:RoundedRectangle(cornerRadius:XeUI.innerRadius))
                    } else {
                        Text(t("系统未提供独立模式。","macOS did not report a separate mode."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else { Text(t("尚未读到稳定的在线屏幕清单。","No stable list of online displays yet.")) }
            HStack {
                Text(t("本次模式变化","Mode changes")+"  \(session.changes)").foregroundStyle(.secondary)
                Spacer()
                if let go {
                    Button(t("图形与显示","Graphics & Display")) { go(.graphics) }
                }
            }
            DisplayTimingView(lang:lang,sampler:session.timing)
        }
    }

    private var storage: some View {
        let t = lang.t
        return Card(title:t("启动盘数据卷","Startup data volume"),
                    subtitle:t("查看可用空间，或核对临时文件读回结果。","Check free space or verify a temporary file."),
                    icon:"internaldrive",tint:.teal) {
            if let v = session.snapshot?.volume {
                let kind = v.ssd.map { $0 ? t("固态盘","SSD") : t("非固态盘","Non-SSD") } ?? t("介质未知","Unknown media")
                LabeledContent(t("连接与介质","Connection and type"),value:(v.bus ?? "—")+"  ·  "+kind)
                if let free = v.free, let total = v.total {
                    LabeledContent(t("可用 / 总容量","Free / total"),value:String(format:"%.1f / %.1f GiB",Double(free)/1073741824,Double(total)/1073741824))
                    ProgressView(value:Double(free),total:Double(total)).tint(.teal)
                        .accessibilityLabel(t("可用空间","Free space"))
                } else { Text(t("容量未知，请在磁盘工具中核实。","Capacity unavailable. Check Disk Utility.")) }
            } else { Text(t("尚未读取到磁盘信息。","No volume information yet.")) }
            Divider()
            VStack(alignment:.leading,spacing:8) {
                Text(t("写入临时文件并逐字节核对 16 MiB。","Write a temporary file and verify all 16 MiB."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button(t("验证读回…","Verify readback…")) { confirm = true }
                    .disabled(session.checking)
                    .confirmationDialog(t("验证启动盘读回？","Verify startup storage?"),isPresented:$confirm) {
                        Button(t("写入并核对 16 MiB","Write and verify 16 MiB")) { session.verify() }
                    } message: {
                        Text(t("写入一次随机临时文件，同步后逐字节读回。文件自动释放，不修改已有文件。","Write random temporary data, sync and compare every byte. The file is discarded automatically. Existing files stay intact."))
                    }
            }
            if session.checking {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(t("正在核对…","Verifying…"))
                }
            } else if let r = session.result {
                HStack {
                    Text(t("本次读回的 16 MiB 与写入内容一致","All 16 MiB read back matched the data written"))
                    Text(r.finished,style:.time).foregroundStyle(.secondary)
                }
            }
            if let r = session.result {
                Text(String(format:t("写入和同步 %.1f ms   ·   读回 %.1f ms","Write and sync %.1f ms   ·   Read %.1f ms"),r.writeSyncMS,r.readMS))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            if let error = session.failure {
                switch error {
                case .space: Text(t("请确认至少有 512 MiB 可用空间后重试。","Check that more than 512 MiB is available."))
                case .location: Text(t("临时目录无法确认为启动数据卷，已停止。","Could not verify that temporary storage is on the startup data volume."))
                case .mismatch: Text(t("内容不一致。请先备份重要数据，再检查磁盘。","Data mismatch. Back up important files and check the disk.")).foregroundStyle(.red)
                default: Text(t("未能完成验证，请检查磁盘状态和临时目录权限。","Check disk status and temporary folder permissions.")+" (\(error.rawValue))")
                }
            }
        }
    }

    private var sleep: some View {
        let t = lang.t
        return Card(title:t("睡眠与唤醒","Sleep and wake"),
                    subtitle:t("本次开机以来的计数。后台唤醒可能不亮屏。","Counts since boot. Dark wakes may leave the display off."),
                    icon:"moon.zzz",tint:.indigo) {
            if let s = session.snapshot?.boot {
                HStack(spacing:16) {
                    reading(t("睡眠","Sleep"),String(s.sleep))
                    Divider()
                    reading(t("后台唤醒","Dark wakes"),String(s.darkWake))
                    Divider()
                    reading(t("用户唤醒","User wakes"),String(s.userWake))
                }.fixedSize(horizontal:false,vertical:true).padding(14)
                    .background(XeUI.brand.opacity(0.06),in:RoundedRectangle(cornerRadius:XeUI.innerRadius))
                if s.sleep == 0 {
                    Text(t("本次开机后还没有睡眠记录。下次正常唤醒后再检查。","No sleep recorded since boot. Check after the next normal wake.")).foregroundStyle(.secondary)
                }
            } else { Text(t("本次开机的计数暂不可用。","Boot counters unavailable.")) }
            WakeSummary(lang:lang,monitor:wake)
        }
    }
}

struct DisplayIntervals {
    let count: Int
    let medianMS, p95MS, maxMS: Double
    init?(_ ticks: [Double]) {
        guard ticks.count >= 31 else { return nil }
        let gaps = zip(ticks.dropFirst(),ticks).map { ($0.0-$0.1)*1000 }
        guard gaps.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let ordered = gaps.sorted()
        count = ordered.count
        medianMS = (ordered[(count-1)/2] + ordered[count/2])/2
        p95MS = ordered[(count*95+99)/100-1]
        maxMS = ordered[count-1]
    }
}

// Measures main-thread callback delivery, not panel scan-out or app frame rate.
@MainActor final class DisplaySampler: NSObject, ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var missing = false
    @Published private(set) var sample: DisplayIntervals?
    private var link: CADisplayLink?
    private var end: Task<Void,Never>?
    private var ticks = [Double]()

    func cancel() {
        end?.cancel()
        end = nil
        link?.invalidate()
        link = nil
        running = false
        sample = nil
        missing = false
        ticks.removeAll(keepingCapacity:true)
    }
    func start() {
        cancel()
        guard let screen = NSScreen.screens.first else { missing = true; return }
        running = true
        let next = screen.displayLink(target:self,selector:#selector(tick(_:)))
        link = next
        next.add(to:.main,forMode:.common)
        end = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let stats = DisplayIntervals(ticks)
            cancel()
            sample = stats
            missing = stats == nil
        }
    }
    @objc private func tick(_ sender:CADisplayLink) {
        if sender === link { ticks.append(CACurrentMediaTime()) }
    }
}

struct DisplayTimingView: View {
    let lang: Lang
    @ObservedObject var sampler: DisplaySampler

    var body: some View {
        let t = lang.t
        Divider()
        VStack(alignment:.leading,spacing:8) {
            Text(t("测量 XeControl 收到显示刷新通知的间隔。窗口遮挡和系统负载都可能影响结果，不能据此判断游戏帧率。",
                   "Measures refresh callbacks to XeControl. Window visibility and system load can affect timings. This does not measure game FPS."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button(t("采样主屏 3 秒","Sample primary for 3 s")) { sampler.start() }
                .buttonStyle(XePrimary(compact:true)).disabled(sampler.running)
        }
        if sampler.running {
            HStack {
                ProgressView().controlSize(.small)
                Text(t("请保持窗口可见…","Keep the window visible…"))
                Button(t("取消","Cancel")) { sampler.cancel() }
            }
        } else if let s = sampler.sample {
            Text(String(format:t("%d 次间隔  ·  中位 %.1f  ·  P95 %.1f  ·  最长 %.1f ms",
                                  "%d intervals  ·  Median %.1f  ·  P95 %.1f  ·  Max %.1f ms"),
                        s.count,s.medianMS,s.p95MS,s.maxMS)).monospacedDigit().fixedSize(horizontal:false,vertical:true)
        } else if sampler.missing {
            Text(t("未取得足够读数。请确认主屏已点亮。","Too few samples. Check that the primary display is awake."))
        }
    }
}
