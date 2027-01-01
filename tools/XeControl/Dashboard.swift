import SwiftUI
import AppKit
import Metal
import UniformTypeIdentifiers

// MARK: - Unified Design System & Reusable Components

enum XeUI {
    static let pagePadding: CGFloat = 32
    static let brand=Color(red:0.03,green:0.42,blue:0.89)
    static func shade(_ scheme:ColorScheme,_ light:Int,_ dark:Int)->Color {
        let rgb=scheme == .dark ? dark : light
        return Color(red:Double(rgb >> 16)/255,green:Double(rgb >> 8 & 255)/255,blue:Double(rgb & 255)/255)
    }
    static func canvas(_ scheme:ColorScheme)->Color { shade(scheme,0xf4f6fa,0x171a20) }
    static func card(_ scheme:ColorScheme)->Color { shade(scheme,0xffffff,0x252931) }
    static func line(_ scheme:ColorScheme)->Color { shade(scheme,0xdde3ed,0x3c414b) }
    static func sky(_ scheme:ColorScheme)->Color { shade(scheme,0xe3f0ff,0x243d5c) }
    static func accentInk(_ scheme:ColorScheme)->Color { shade(scheme,0x075dbd,0x83c2ff) }
    static let selection = LinearGradient(colors:[Color(red:0.055,green:0.41,blue:0.87),
        Color(red:0.025,green:0.325,blue:0.78)],startPoint:.topLeading,endPoint:.bottomTrailing)
    static let cardGap: CGFloat = 14
    static let cardPadding: CGFloat = 22
    static let cardRadius: CGFloat = 16
    static let innerRadius: CGFloat = 9
    static let badgeSize: CGFloat = 24
    static let badgeRadius: CGFloat = 6
    static let contentMaxWidth: CGFloat = 1260
}

// Split-view columns may host their own AppKit appearance. Resolve the same
// persisted choice inside each column, including live changes in Settings.
@propertyWrapper struct XePalette:DynamicProperty {
    @Environment(\.colorScheme) private var system
    @AppStorage("xe.appearance") private var preference="light"
    var wrappedValue:ColorScheme {
        switch preference {
        case "dark": .dark
        case "light": .light
        default: system
        }
    }
}

struct XeBadge:View {
    private static let icon = Bundle.main.url(forResource:"AppIcon",withExtension:"icns").flatMap { NSImage(contentsOf:$0) }
    var side:CGFloat=37
    var body:some View {
        Group {
            if let icon = Self.icon {
                Image(nsImage:icon).resizable().interpolation(.high)
            } else {
                Text("Xe").font(.system(size:side*0.42,weight:.semibold,design:.rounded))
                    .foregroundStyle(.white).frame(width:side*0.84,height:side*0.84)
                    .background(XeUI.selection,in:RoundedRectangle(cornerRadius:side*0.19))
            }
        }.frame(width:side,height:side).accessibilityHidden(true)
    }
}

struct XeDisclosure: DisclosureGroupStyle {
    @AppStorage("interfaceLanguage") private var lang = Lang.systemDefault

    func makeBody(configuration:Configuration) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack {
                    configuration.label
                    Spacer()
                    Image(systemName:configuration.isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width:22,height:22)
                        .accessibilityHidden(true)
                }.frame(minHeight:26).contentShape(Rectangle())
            }.buttonStyle(RowStyle())
                .accessibilityValue(configuration.isExpanded ? lang.t("已展开","Expanded") : lang.t("已收起","Collapsed"))
            if configuration.isExpanded { configuration.content }
        }
    }
    private struct RowStyle:ButtonStyle {
        func makeBody(configuration:Configuration) -> some View {
            configuration.label.modifier(XePressFeedback(pressed:configuration.isPressed))
        }
    }
}

// Keep the hit target fixed while the label responds to the pointer and keyboard.
struct XePressFeedback: ViewModifier {
    let pressed: Bool
    var radius: CGFloat = XeUI.innerRadius
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content:Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius:radius,style:.continuous)
                    .fill(pressed ? Color.black.opacity(0.15) : Color.primary.opacity(enabled && hovered ? 0.055 : 0))
                    .allowsHitTesting(false)
            }
            .scaleEffect(pressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration:0.11),value:pressed)
            .onHover { hovered = $0 }
    }
}

struct XeActionButton: ButtonStyle {
    // NSMenu follows the system even when the dashboard forces a different appearance.
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    let primary: Bool
    let width: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
            .frame(width: width, height: 32)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background(primary ? XeUI.brand : XeUI.canvas(scheme), in: RoundedRectangle(cornerRadius: XeUI.innerRadius))
            .overlay {
                if !primary {
                    RoundedRectangle(cornerRadius: XeUI.innerRadius).strokeBorder(XeUI.line(scheme))
                }
            }
            .contentShape(Rectangle())
            .modifier(XePressFeedback(pressed:configuration.isPressed))
            .opacity(enabled ? 1 : 0.5)
    }
}

struct XePrimary: ButtonStyle {
    var compact=false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:compact ? 13 : 14,weight:.semibold))
            .foregroundStyle(.white).padding(.horizontal,compact ? 12 : 16).frame(height:compact ? 29 : 36)
            .background(XeUI.selection,in:RoundedRectangle(cornerRadius:9))
            .modifier(XePressFeedback(pressed:configuration.isPressed))
            .shadow(color:XeUI.brand.opacity(0.16),radius:2,y:2)
            .opacity(enabled ? 1 : 0.55)
    }
}

// Keep both views alive when resizing across the column breakpoint.
struct XePair: Layout {
    let leading: CGFloat
    let trailing: CGFloat
    var equalHeight = false
    private var gap: CGFloat { XeUI.cardGap }

    private func frames(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        let split = views.count == 2 && width >= leading + trailing + gap
        let first = ((width - gap) * leading / (leading + trailing)).rounded(.down)
        var y:CGFloat = 0
        var result = views.indices.map { i in
            let x = split && i == 1 ? first + gap : 0
            let w = split && i == 0 ? first : width - x
            let h = views[i].sizeThatFits(.init(width:w,height:nil)).height
            let rect = CGRect(x:x,y:y,width:w,height:h)
            if !split { y += h + gap }
            return rect
        }
        if split && equalHeight {
            let height = max(result[0].height,result[1].height)
            for i in result.indices { result[i].size.height = height }
        }
        return result
    }

    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        let width = min(proposal.width ?? leading,XeUI.contentMaxWidth)
        return CGSize(width:width,height:frames(width,subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        for (view,rect) in zip(subviews,frames(bounds.width,subviews)) {
            view.place(at:CGPoint(x:bounds.minX+rect.minX,y:bounds.minY+rect.minY),
                       anchor:.topLeading,proposal:ProposedViewSize(rect.size))
        }
    }
}

// Keep the native, draggable thumb. An overlay takes no space from the
// trailing margin even with a mouse attached. Never change global defaults.
struct XeScrollEdge: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self,name:NSScroller.preferredScrollerStyleDidChangeNotification,object:nil)
            guard window != nil else { return }
            center.addObserver(self,selector:#selector(install),name:NSScroller.preferredScrollerStyleDidChangeNotification,object:nil)
            install()
        }
        // SwiftUI reapplies the mouse preference after attachment. Wait for
        // its first layout pass, including when the input device changes.
        @objc private func install() {
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(40)) { [weak self] in
                self?.configure()
            }
        }
        func configure() {
            guard let scroll = enclosingScrollView else { return }
            if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            if !scroll.autohidesScrollers { scroll.autohidesScrollers = true }
            if scroll.verticalScroller?.controlSize != .small { scroll.verticalScroller?.controlSize = .small }
        }
    }
    func makeNSView(context:Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView:Anchor,context:Context) { nsView.configure() }
}

struct XePage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: XeUI.cardGap) {
                content
            }
            .frame(maxWidth: XeUI.contentMaxWidth, alignment: .leading)
            .padding(.horizontal,XeUI.pagePadding).padding(.bottom,26).padding(.top,1)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(XeScrollEdge().frame(width:0,height:0))
        }.scrollBounceBehavior(.basedOnSize,axes:.vertical)
    }
}

private struct XeSurfaceModifier: ViewModifier {
    @XePalette private var scheme:ColorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let tint: Color?
    var hero=false
    var inset:CGFloat=XeUI.cardPadding
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: XeUI.cardRadius, style: .continuous)
        let edge = tint ?? (hero ? XeUI.accentInk(scheme) : nil)
        let stroke = edge?.opacity(scheme == .dark ? 0.33 : 0.22) ?? XeUI.line(scheme)
        content
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(shape)
            .background {
                shape.fill(XeUI.card(scheme))
                    .shadow(color:.black.opacity(scheme == .dark ? 0.16 : 0.055),radius:3,y:2)
                if let tint {
                    shape.fill(tint.opacity(scheme == .dark ? 0.14 : 0.07))
                } else if hero {
                    shape.fill(RadialGradient(colors:[XeUI.sky(scheme),XeUI.card(scheme)],center:.topLeading,startRadius:0,endRadius:560))
                }
            }
            .environment(\.colorScheme,scheme)
            .overlay {
                shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.48) : stroke,lineWidth:1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func xeCardSurface(tint: Color? = nil,hero:Bool=false,inset:CGFloat=XeUI.cardPadding) -> some View {
        modifier(XeSurfaceModifier(tint:tint,hero:hero,inset:inset))
    }
}

struct RefreshReadback: View {
    @XePalette private var scheme:ColorScheme
    let date: Date
    let result: String
    var warning = false

    var body: some View {
        Label(result + " · " + date.formatted(date:.omitted,time:.standard),
              systemImage:warning ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.callout).monospacedDigit()
            .foregroundStyle(warning ? XeUI.shade(scheme,0x9d4800,0xffbc73) : Color.secondary)
            .symbolEffect(.bounce,value:date)
    }
}

struct Card<Content: View>: View {
    let title: String
    let subtitle: String?
    let icon: String
    let tint: Color
    @ViewBuilder let content: Content

    init(title: String, subtitle: String? = nil, icon: String, tint: Color, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: XeUI.badgeSize, height: XeUI.badgeSize)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: XeUI.badgeRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            content
        }
        .xeCardSurface()
    }
}

struct StatusPill: View {
    let text: String
    let ok: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(ok ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background((ok ? Color.green : Color.orange).opacity(0.14), in: Capsule())
    }
}

struct ReportBox: View {
    let text: String
    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "—" : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08), lineWidth: 1))
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

// MARK: - Tab 2: Everyday Enhancements (Actionable Tools)

#if XE_CONTROL
enum StudioResult: Equatable, Sendable {
    case verified, unavailable, captureError, renderingError, pixelError, readbackError, pressure, unstableReports
    static func guarded(_ findings: [Finding]) -> Self {
        guard !findings.contains(where: { ($0.topic == .memory || $0.topic == .heat) && $0.state == .issue })
            else { return .pressure }
        let folder = URL(fileURLWithPath:"/Library/Logs/DiagnosticReports")
        var result = StudioResult.unavailable
        guard GPUHistory.scan(folder,between:{ result = autoreleasepool { run() } }) != nil else {
            return .unstableReports
        }
        return result
    }
    var verdict: Verdict {
        switch self {
        case .verified: .good
        case .unavailable,.captureError,.pressure,.unstableReports: .unknown
        case .pixelError,.readbackError,.renderingError: .attention
        }
    }
    static func run() -> Self {
        switch StudioReadiness.inspect(Bundle.main.bundleURL) {
        case .ready: break
        case .capture: return .captureError
        default: return .unavailable
        }
        let frame = XeLoad(nil,nil,1)
        guard frame.message.isEmpty, let a = frame.before, let b = frame.after,
              let c = XeCompare(frame,0.5) else {
            return frame.message.contains("Metal 捕获") ? .captureError : .renderingError
        }
        guard check(a,b,c) else { return .pixelError }
        return XeCheckSplit(frame) ? .verified : .readbackError
    }
    static func check(_ a:CGImage,_ b:CGImage,_ c:CGImage) -> Bool {
        guard [a,b,c].allSatisfy({ $0.width == a.width && $0.height == a.height &&
            $0.bitsPerPixel == 32 && $0.bytesPerRow >= a.width*4 }),
            a.width >= 2, a.width % 2 == 0,
            let u = a.dataProvider?.data, let v = b.dataProvider?.data, let w = c.dataProvider?.data else { return false }
        return withExtendedLifetime((u,v,w)) {
            guard let l = CFDataGetBytePtr(u), let r = CFDataGetBytePtr(v), let s = CFDataGetBytePtr(w),
                  CFDataGetLength(u) >= a.height*a.bytesPerRow,
                  CFDataGetLength(v) >= b.height*b.bytesPerRow,
                  CFDataGetLength(w) >= c.height*c.bytesPerRow else { return false }
            var changed = false
            let half = a.width*2
            for y in 0..<a.height {
                let x = l+y*a.bytesPerRow, z = r+y*b.bytesPerRow, row = s+y*c.bytesPerRow
                guard memcmp(row,x,half)==0, memcmp(row+half,z+half,half)==0 else { return false }
                if memcmp(x,z,2*half) != 0 { changed = true }
            }
            return changed
        }
    }
    func message(_ l:Lang) -> String {
        switch self {
        case .verified: l.t("内置场景绘制和黑白处理通过。三处分割逐像素一致，旧图完好，读回缓冲已释放。","Scene and mono filter passed. Three splits matched pixel for pixel. The earlier image stayed intact and its buffer was released.")
        case .pressure: l.t("系统负载过高，已跳过绘制。","System under pressure. Drawing skipped.")
        case .unstableReports: l.t("无法确认测试期间的 GPU 重启记录，请先检查系统报告。",
            "GPU reset records could not be verified. Check system reports first.")
        case .readbackError: l.t("连续读回未通过。请保存体检报告并核对显卡驱动。","Repeated readback failed. Save the checkup report and review the graphics driver.")
        case .unavailable: l.t("环境已变化，先重新检测设备和图像库。","The environment changed. Rescan the device and library.")
        case .captureError: l.t("编译器拒绝请求，请核对 Metal 捕获设置。","The compiler rejected the request. Check Metal capture settings.")
        case .renderingError: l.t("未能完成绘制或处理。请核对系统和驱动版本。","Drawing or processing failed. Check the OS and graphics driver.")
        case .pixelError: l.t("画面未改变或对比图不一致。请保留原图。","Image unchanged or comparison mismatch. Keep your original.")
        }
    }
}
#endif

struct EnhanceTab: View {
    let lang: Lang
    var engineeringMode: Bool = XeMode.defaultEngineering

    var body: some View {
        XePage {
            XePair(leading:610,trailing:510) {
                DisplaySummary(lang:lang,engineeringMode:engineeringMode)
                DisplayScenesCard(lang:lang)
            }
            if !XeHost.current.isIntel {
                HStack(spacing:12) {
                    Image(systemName:"memorychip").foregroundStyle(.blue).frame(width:32,height:32).background(.blue.opacity(0.09),in:RoundedRectangle(cornerRadius:9))
                    VStack(alignment:.leading,spacing:4) {
                        Text(lang.t("统一内存","Unified memory")).fontWeight(.semibold)
                        Text(lang.t("CPU 与 GPU 按需共享，容量由 macOS 管理。","Shared by CPU and GPU on demand, managed by macOS.")).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(ProcessInfo.processInfo.physicalMemory >> 30) GB").fontWeight(.semibold)
                }.xeCardSurface()
            } else {
                BudgetCard(lang:lang)
            }
        }
    }
}

struct ContinuityCard: View {
    let lang: Lang
    @State private var reading: ContinuitySnapshot?
    @State private var revision = 0
    private let settings = URL(string:"x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension")!

    var body: some View {
        let t = lang.t
        VStack(alignment:.leading,spacing:10) {
            Text(t("跨设备连接","Device connections")).fontWeight(.semibold)
            if let reading {
                ForEach(reading.rows(lang).prefix(3)) { row in
                    Link(destination:settings) {
                        HStack {
                            Text(row.title)
                            Spacer(minLength:12)
                            Text(row.value).foregroundStyle(XeUI.brand)
                            Image(systemName:"arrow.up.right").font(.caption.weight(.medium)).foregroundStyle(XeUI.brand)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(t("打开系统设置中的隔空投送与接力","Open AirDrop & Handoff in System Settings"))
                    .help(row.help)
                }
                HStack {
                    Text(t("连续互通相机","Continuity Camera"))
                    Spacer()
                    Text(t("在应用中选择 iPhone","Select iPhone in the app")).foregroundStyle(.secondary)
                }
            } else {
                ProgressView(t("正在读取设置…","Reading settings…")).controlSize(.small)
            }
        }
        .xeCardSurface()
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            revision += 1
        }
        .task(id:revision) {
            let result = await Task.detached { ContinuitySnapshot.capture() }.value
            guard !Task.isCancelled else { return }
            reading = result
        }
    }
}

struct BudgetCard: View {
    let lang: Lang
    private let preview: BudgetReading?
    @State private var reading: BudgetReading?
    @State private var manual = false
    @State private var index = 0
    @State private var saved: URL?
    @State private var failure = ""

    init(lang: Lang, preview: BudgetReading? = nil) {
        self.lang = lang
        self.preview = preview
        _reading = State(initialValue: preview)
        if let preview {
            let values = BudgetPlan.choices(preview.ram)
            let choice = preview.manual.flatMap { values.firstIndex(of:$0) }
            _manual = State(initialValue: choice != nil)
            _index = State(initialValue: choice ?? max(0,values.count - 1))
        }
    }

    private func export(ram: Int, mb: Int?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = lang.t("选择离线 OpenCore config.plist。","Choose an offline OpenCore config.plist.")
        guard panel.runModal() == .OK, let source = panel.url else { return }
        saved = nil
        failure = ""
        do { saved = try BudgetPlan.export(source,ram:ram,mb:mb) }
        catch { failure = error.localizedDescription }
    }

    var body: some View {
        let t = lang.t
        VStack(alignment:.leading,spacing:10) {
            if let reading {
                let values = BudgetPlan.choices(reading.ram)
                if reading.tgl, !values.isEmpty {
                    let selected = manual ? values[index] : workingSetMB(reading.ram)
                    HStack(spacing:12) {
                        Text(t("共享显存预算","Shared GPU memory")).fontWeight(.semibold)
                        Picker(t("预算方式","Budget mode"),selection:$manual) {
                            Text(t("自动","Auto")).tag(false)
                            Text(t("手动","Manual")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width:145)
                        Group {
                            if manual {
                                Slider(value:Binding(
                                    get:{ Double(index) },
                                    set:{ index = max(0,min(values.count - 1,Int($0.rounded()))) }
                                ),in:0...Double(values.count - 1),step:1)
                                    .tint(.blue)
                            } else {
                                GeometryReader { geometry in
                                    let travel = max(0, geometry.size.width - 16)
                                    let position = CGFloat(values.firstIndex(of:selected) ?? values.count - 1)
                                        / CGFloat(max(1,values.count - 1))
                                    ZStack(alignment:.leading) {
                                        Capsule().fill(Color.secondary.opacity(0.35)).frame(height:5)
                                        Circle().fill(Color(nsColor:.systemGray))
                                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.8),lineWidth:1.5))
                                            .frame(width:16,height:16)
                                            .offset(x:travel * position)
                                    }.frame(height:geometry.size.height)
                                }
                                .allowsHitTesting(false)
                                .accessibilityElement(children:.ignore)
                                .accessibilityAddTraits(.isStaticText)
                            }
                        }
                        .frame(minWidth:80,idealHeight:24,maxHeight:24)
                        .accessibilityLabel(t("共享显存上限","Shared GPU limit"))
                        .accessibilityValue(BudgetReading.amount(selected))
                        Text(BudgetReading.amount(selected)).monospacedDigit().fontWeight(.medium)
                        Button(t("导出配置副本…","Export config copy…")) {
                            export(ram:reading.ram,mb:manual ? selected : nil)
                        }
                    }
                    Text(manual
                        ? t("只导出副本。使用兼容驱动和新配置启动后，再体检核对实际额度。",
                            "This exports a copy only. Manual limits require a compatible driver and boot configuration. Check after restart.")
                        : t("自动按内存容量推荐上限。切换到手动可拖动滑钮。导出副本不会改变当前显存。",
                            "Auto recommends a limit based on system RAM. Switch to Manual to drag the slider. Exporting a copy leaves current memory settings unchanged."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let saved {
                        Button(t("在访达中查看副本","Show copies in Finder")) { NSWorkspace.shared.open(saved) }
                            .buttonStyle(.link)
                    }
                    if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
                } else {
                    Text(reading.advice(lang)).foregroundStyle(.secondary)
                }
            } else {
                ProgressView(t("正在读取显存预算…","Reading GPU budget…")).controlSize(.small)
            }
        }
        .xeCardSurface()
        .task {
            guard preview == nil else { return }
            let result = await Task.detached { BudgetReading.capture() }.value
            guard !Task.isCancelled else { return }
            let values = BudgetPlan.choices(result.ram)
            index = result.manual.flatMap { values.firstIndex(of:$0) } ?? max(0,values.count - 1)
            manual = result.manual.map(values.contains) ?? false
            reading = result
        }
        .onChange(of:manual) { _,_ in saved = nil; failure = "" }
        .onChange(of:index) { _,_ in saved = nil; failure = "" }
    }
}

struct AboutXeControl: View {
    let lang: Lang
    @Environment(\.dismiss) private var dismiss
    @State private var showingLicenses = false
    @XePalette private var scheme:ColorScheme

    var body: some View {
        let t = lang.t
        VStack(alignment:.leading,spacing:20) {
            HStack(spacing:16) {
                XeBadge(side:68).shadow(color:XeUI.brand.opacity(0.20),radius:6,y:3)
                VStack(alignment:.leading,spacing:4) {
                    Text("XeControl").font(.title.bold()).tracking(-0.45).accessibilityAddTraits(.isHeader)
                    Text(t("版本 \(XeRelease.version)（\(XeRelease.build)）",
                           "Version \(XeRelease.version) (\(XeRelease.build))"))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination:URL(string:"https://github.com/Audrey-cn/MacField")!) {
                    HStack(spacing:9) {
                        Text("Audrey").font(.custom("Snell Roundhand",size:31))
                            .foregroundStyle(XeUI.accentInk(scheme)).rotationEffect(.degrees(-6))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Audrey-cn · GitHub")
                .help("github.com/Audrey-cn/MacField")
            }
            Divider()
            VStack(alignment:.leading,spacing:7) {
                Label(t("数据与权限","Data & permissions"),systemImage:"lock.shield.fill")
                    .font(.headline).foregroundStyle(XeUI.accentInk(scheme)).accessibilityAddTraits(.isHeader)
                Text(t("体检结果保存在本机，分享前请核对内容。体检无需屏幕录制权限。共享本机屏幕时，可在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中为 XeControl 授权。",
                       "Checkups stay on this Mac and need no screen recording access. Review reports before sharing. To share this screen, allow XeControl in System Settings → Privacy & Security → Screen & System Audio Recording."))
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Label(t("联系与反馈","Contact & feedback"),systemImage:"bubble.left.and.bubble.right.fill")
                        .font(.headline).foregroundStyle(XeUI.accentInk(scheme)).accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                FeedbackActions(lang:lang)
            }
            Divider()
            HStack {
                Button(t("图标许可证","Icon licenses")) { showingLicenses = true }
                Spacer()
                Button(t("完成","Done")) { dismiss() }.buttonStyle(XePrimary(compact:true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width:520)
        .background(LinearGradient(colors:[XeUI.sky(scheme),XeUI.card(scheme),XeUI.card(scheme)],
                                   startPoint:.topLeading,endPoint:.bottom))
        .environment(\.colorScheme,scheme)
        .onExitCommand { dismiss() }
        .sheet(isPresented:$showingLicenses) {
            VStack(alignment:.leading,spacing:14) {
                Text(t("图标许可证","Icon licenses")).font(.headline)
                ScrollView {
                    Text(RailIcon.credits).font(.callout).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
                Button(t("完成","Done")) { showingLicenses = false }
                    .keyboardShortcut(.defaultAction).frame(maxWidth:.infinity,alignment:.trailing)
            }
            .padding(24).frame(width:520,height:420)
            .onExitCommand { showingLicenses = false }
        }
    }
}
