import SwiftUI
import AppKit

enum XeMode {
    #if XE_TEST
    static let defaultEngineering = true
    #else
    static let defaultEngineering = false
    #endif
}

enum SectionTab: String, CaseIterable, Hashable, Identifiable {
    case overview, performance, enhance, graphics, hub, bench, connections, workshop, diagnostics, devices, maintenance
    // One ordering for the sidebar, menu bar, shortcuts, search and launch preference.
    static func visible(engineering: Bool, host: XeHost = .current) -> [Self] {
        var pages: [Self] = [.overview, .performance, .graphics, .hub]
        if engineering { pages += [.workshop, .maintenance] }
        return pages
    }
    static var consumerTabs: [Self] { visible(engineering:false) }
    static var labTabs: [Self] { Array(visible(engineering:true).dropFirst(consumerTabs.count)) }
    var isLabOnly: Bool { !Self.consumerTabs.contains(self) }

    static func metricIcon(_ key:String)->String {
        switch key {
        case "cpu": "cpu"
        case "gpu": "square.3.layers.3d"
        case "memory","ram": "memorychip"
        case "temp": "thermometer.medium"
        case "watts": "bolt"
        case "net": "arrow.up.arrow.down"
        default: "slider.horizontal.3"
        }
    }
    static func readouts(_ l: Lang, host: XeHost = .current) -> [(String,String)] {
        var options = [("cpu","CPU"), ("gpu","GPU"), ("memory",l.t("内存","RAM")), ("net",l.t("网速","Network"))]
        if host.isIntel { options += [("watts",l.t("封装功耗","Package power")), ("temp",l.t("温度","Temperature"))] }
        return options
    }
    static func readout(_ raw: String, host: XeHost = .current) -> String {
        let allowed = Set(readouts(.en,host:host).map { $0.0 })
        var seen = Set<String>()
        let keys = raw.split(separator:",").map(String.init).filter { allowed.contains($0) && seen.insert($0).inserted }
        return keys.isEmpty ? "icon" : keys.joined(separator:",")
    }
    // The 11th page cannot reuse Command-1.
    static func shortcut(_ index: Int) -> String {
        (index < 10 ? "⌘" : "⌥⌘") + String((index+1)%10)
    }
    func resolved(engineering: Bool, host: XeHost = .current) -> Self {
        if Self.visible(engineering:engineering,host:host).contains(self) { return self }
        switch self {
        case .enhance: return .performance
        case .connections: return .hub
        default: return .overview
        }
    }
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: "macwindow"
        case .performance: "waveform.path.ecg"
        case .enhance: "bolt.fill"
        case .graphics: "display"
        case .hub: "display.2"
        case .bench: "film"
        case .connections: "antenna.radiowaves.left.and.right"
        case .workshop: "externaldrive"
        case .devices: "checklist"
        case .maintenance: "clock.arrow.circlepath"
        case .diagnostics: "stethoscope"
        }
    }
    func name(_ l: Lang) -> String {
        switch self {
        case .overview: l.t("本机概览","Overview")
        case .performance: l.t("性能与电源","Performance & Power")
        case .enhance: l.t("电源与散热","Power & Thermals")
        case .graphics: l.t("图形与显示","Graphics & Display")
        case .hub: l.t("多端互联","Device Hub")
        case .bench: l.t("媒体引擎","Media Engine")
        case .connections: l.t("连接与睡眠","Connectivity & Sleep")
        case .workshop: XeHost.current.isIntel ? l.t("EFI 管理","EFI Manager") : l.t("离线 EFI 检查","Offline EFI")
        case .devices: l.t("硬件检查详情","Hardware details")
        case .maintenance: l.t("设置备份与恢复","Backup & Restore")
        case .diagnostics: l.t("故障诊断","Diagnostics")
        }
    }
    func displayName(_ l: Lang, engineering: Bool) -> String {
        name(l)
    }
}

struct CheckMark: Codable, Identifiable {
    var id: Date { date }
    let date: Date
    let flagged, pending, resets: Int?
    init(_ report: Checkup, history: GPUHistory?) {
        date = report.date
        flagged = report.flagged
        pending = report.results.filter { $0.state == .unknown }.count
        resets = history?.day
    }
}

@MainActor final class ControlCenter: ObservableObject {
    @Published var navigation = NavigationTrail()
    @Published var showingSettings=false
    var engineering: Bool { store.object(forKey:"xe.engineeringMode") as? Bool ?? XeMode.defaultEngineering }
    func route(_ page: SectionTab) -> SectionTab { page.resolved(engineering: engineering) }
    var tab: SectionTab {
        get { navigation.current }
        set { showingSettings=false; navigation.visit(route(newValue)) }
    }
    @Published var panel: PanelRoute?
    @Published var focusPower = false
    @Published var followUp: Finding?
    @Published var comparison: CheckChanges?
    private var baseline: Checkup?
    let efi = EFISelection()

    func investigate(_ finding: Finding) {
        baseline = report
        panel = nil
        followUp = finding
        if finding.topic.destination.isLabOnly && SectionTab.labTabs.contains(finding.topic.destination) {
            store.set(true,forKey:"xe.engineeringMode")
        }
        tab = finding.topic.destination
    }

    func finishGuidance() {
        followUp = nil
        baseline = nil
    }

    func accept(_ new: Checkup, gpu: GPUHistory?, remember: Bool) {
        comparison = nil
        if remember {
            if let old = baseline ?? report, old.language == new.language {
                comparison = CheckChanges(old,new)
            }
            timeline = Array(([CheckMark(new,history:gpu)] + timeline).prefix(20))
            store.set(try? JSONEncoder().encode(timeline), forKey: Self.key)
            store.set(true, forKey:"introComplete2")
            baseline = nil
            followUp = nil
        }
        resets = gpu
        report = new
    }
    @Published var checking = false
    @Published var mediaTimeout = false
    @Published var snapshot: SiliconSnapshot?
    @Published var report: Checkup?
    @Published var resets: GPUHistory?
    @Published var schedule: Scheduling?
    @Published private(set) var timeline = [CheckMark]()
    let maintenance: MaintenanceStore
    let history: TrendHistory
    let wake = WakeMonitor()
    let devices = DeviceSession()
    let power = PowerSession()
    private var requestedLanguage: Lang?
    @Published var revealCheckup = false

    func showResults() {
        panel = nil
        tab = .overview
        revealCheckup = true
    }
    private var pendingSave = false
    private let store: UserDefaults
    private static let key = "checkTimeline2"

    init(store: UserDefaults = .standard) {
        self.store = store
        maintenance = MaintenanceStore(store)
        history = TrendHistory(store:store)
        let seconds = store.integer(forKey:"xe.span")
        history.span = seconds == 180 ? 300 : ([60,300,900].contains(seconds) ? seconds : 60)
        if let raw = store.string(forKey:"xe.launchPage"), let first = SectionTab(rawValue:raw),
           SectionTab.visible(engineering:engineering).contains(first) {
            navigation = NavigationTrail(startingAt:first)
        }
        if let data = store.data(forKey: Self.key),
           let records = try? JSONDecoder().decode([CheckMark].self, from: data) {
            timeline = Array(records.prefix(20))
            if !timeline.isEmpty && store.object(forKey:"introComplete2") == nil {
                store.set(true,forKey:"introComplete2")
            }
        }
    }

    func clear() {
        timeline = []
        comparison = nil
        baseline = nil
        store.removeObject(forKey: Self.key)
    }

    func refresh(_ lang: Lang, open: Bool = false, remember: Bool = false, translated: Checkup? = nil) {
        if open { panel = nil; tab = .overview }
        pendingSave = pendingSave || remember
        requestedLanguage = lang
        guard !checking else { return }
        checking = true
        let manual = pendingSave
        let previous = manual ? translated : report
        let testGraphics = manual && translated == nil
        Task {
            let (pair, gpu, topology) = await Task.detached(priority: .utility) {
                let history = GPUHistory.read()
                let pair = Checkup.capture(lang,resets:history,testGraphics:testGraphics,previous:previous)
                return (pair, history, XeHost.current.isIntel ? Scheduling.capture() : nil)
            }.value
            if let next = requestedLanguage, next != lang || (pendingSave && !manual) {
                checking = false
                // A language change must not submit a second test. A click that
                // arrived during an automatic refresh still needs its first one.
                refresh(next, translated: manual ? pair.1 : nil)
                return
            }
            snapshot = pair.0
            schedule = topology
            accept(pair.1,gpu:gpu,remember:pendingSave)
            checking = false
            if pendingSave && tab == .overview && !showingSettings && panel == nil { revealCheckup = true }
            pendingSave = false
        }
    }

    func refreshReports(_ lang: Lang) async {
        let (gpu, held) = await Task.detached(priority: .utility) {
            let current = GPUHistory.read()
            return (current, current?.hold ?? GPUHistory.hasHold())
        }.value
        guard !Task.isCancelled else { return }
        let displayedHold = report?.results.contains { $0.topic == .hold } ?? false
        if gpu != resets || (XeHost.current.isIntel && held != displayedHold) {
            if !checking { refresh(lang) }
        } else { resets = gpu }
    }

}

#if !XE_TEST
@main
struct XeControl: App {
    @StateObject private var center = ControlCenter()
    @NSApplicationDelegateAdaptor(ExitReview.self) private var delegate
    @AppStorage("interfaceLanguage") private var lang = Lang.systemDefault
    @AppStorage("xe.menuReadout") private var readout = "icon"
    @AppStorage("xe.showMenuBar") private var showMenuBar = true
    @AppStorage("xe.menuInPanel") private var menuInPanel=false
    @AppStorage("xe.menuBarReadout") private var barReadout:String?
    @AppStorage("xe.engineeringMode") private var engineeringMode = XeMode.defaultEngineering
    @Environment(\.openWindow) private var openWindow
    #if XE_CONTROL
    init() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--assistant-brief"]) {
            let language = Lang.systemDefault
            let evidence = AssistantEvidence.capture(language)
            print(AssistantBrief.document(language, local: evidence, report: nil, attachment: nil))
            exit(0)
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--login-status"]) {
            print("login_item="+LoginStartup.statusName)
            exit(0)
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--studio-verify"]) {
            let report = Checkup.capture(.en,testGraphics:true).1
            guard let row = report.results.first(where: { $0.topic == .metal }) else { exit(1) }
            let verified = report.graphicsCheck?.result == .verified && row.state == .good
            print("studio_verify=\(verified ? "verified" : "unverified")")
            print(row.detail)
            exit(verified ? 0 : 1)
        }
        StudioCommand.runIfRequested()
    }
    #endif
    var body: some Scene {
        Window("XeControl", id: "main") {
            MainShell(lang: $lang, center: center)
                .frame(minWidth: 970, minHeight: 650)
                .onAppear {
                    delegate.configureStatusBar(center: center, openSettings: { [openWindow,center] in center.showingSettings=true; openWindow(id:"main") }) { [openWindow] in openWindow(id: "main") }
                    #if XE_GUI
                    LanPresence.start()
                    #endif
                    center.wake.start()
                    NSApp.setActivationPolicy(.regular)
                }
                .onChange(of: readout) { _, _ in delegate.syncStatusBar() }
                .onChange(of: barReadout) { _,_ in delegate.syncStatusBar() }
                .onChange(of: lang) { _,_ in delegate.syncStatusBar() }
                .onChange(of: menuInPanel) { _,_ in delegate.syncStatusBar() }
                .onChange(of: showMenuBar) { _, _ in delegate.syncStatusBar() }
        }
        .defaultSize(width: 1200, height: 822)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing:.appInfo) {
                Button(lang.t("关于 XeControl","About XeControl")) {
                    openWindow(id:"main")
                    if center.panel == nil { center.panel = .about }
                }
            }
            CommandGroup(replacing:.appSettings) {
                Button(lang.t("设置…","Settings…")) {
                    center.showingSettings=true
                    openWindow(id:"main")
                }.keyboardShortcut(",",modifiers:.command)
            }
            CommandMenu(lang.t("前往","Go")) {
                let visibleTabs = SectionTab.visible(engineering: engineeringMode)
                ForEach(Array(visibleTabs.enumerated()),id:\.offset) { i, item in
                    Button(item.displayName(lang, engineering: engineeringMode)) { center.tab = item }
                        .keyboardShortcut(KeyEquivalent(Character(String((i+1)%10))), modifiers:i < 10 ? .command : [.option,.command])
                }
                Divider()
                Button(lang.t("一键体检","Run checkup")) { center.tab = .overview; center.refresh(lang,remember:true) }
                    .keyboardShortcut("d").disabled(center.checking || center.panel != nil)
                Button(lang.t("还原所有软件亮度","Reset All Software Brightness")) {
                    ScreenDimming.shared.resetAll()
                }.keyboardShortcut("0",modifiers:[.command,.option])
                Toggle(lang.t("高级工具","Advanced tools"), isOn: $engineeringMode)
                    .keyboardShortcut("e", modifiers: [.command, .option])
            }
        }

    }
}
#endif

// Vector artwork from the interactive design. Keep template rendering for
// selected, inactive and dark appearances, independent of the system symbol set.
struct RailIcon:View {
    let key:String
    var size:CGFloat=19
    static let credits="""
ISC License

Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

---

The MIT License (MIT)

Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""
    private static let shapes:[String:String]=[
        "overview": #"<path d="M18 5a2 2 0 0 1 2 2v8.526a2 2 0 0 0 .212.897l1.068 2.127a1 1 0 0 1-.9 1.45H3.62a1 1 0 0 1-.9-1.45l1.068-2.127A2 2 0 0 0 4 15.526V7a2 2 0 0 1 2-2z" /> <path d="M20.054 15.987H3.946" />"#,
        "performance": #"<path d="M22 12h-2.48a2 2 0 0 0-1.93 1.46l-2.35 8.36a.25.25 0 0 1-.48 0L9.24 2.18a.25.25 0 0 0-.48 0l-2.35 8.36A2 2 0 0 1 4.49 12H2" />"#,
        "graphics": #"<rect width="20" height="14" x="2" y="3" rx="2" /> <line x1="8" x2="16" y1="21" y2="21" /> <line x1="12" x2="12" y1="17" y2="21" />"#,
        "hub": #"<path d="M10 14H3a1.5 1.5 0 0 1-1.5-1.5V5A1.5 1.5 0 0 1 3 3.5h13A1.5 1.5 0 0 1 17.5 5v.5M8 14v3m-3 0h5" /> <rect width="9" height="12" x="13.5" y="8.5" rx="1.5" /> <path d="M17 18h2" />"#,
        "connections": #"<path d="M18 5h4" /> <path d="M20 3v4" /> <path d="M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401" />"#,
        "workshop": #"<path d="M10 16h.01" /> <path d="M2.212 11.577a2 2 0 0 0-.212.896V18a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-5.527a2 2 0 0 0-.212-.896L18.55 5.11A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z" /> <path d="M21.946 12.013H2.054" /> <path d="M6 16h.01" />"#,
        "bench": #"<path d="m12.296 3.464 3.02 3.956" /> <path d="M20.2 6 3 11l-.9-2.4c-.3-1.1.3-2.2 1.3-2.5l13.5-4c1.1-.3 2.2.3 2.5 1.3z" /> <path d="M3 11h18v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" /> <path d="m6.18 5.276 3.1 3.899" />"#,
        "devices": #"<path d="M3 7V5a2 2 0 0 1 2-2h2" /> <path d="M17 3h2a2 2 0 0 1 2 2v2" /> <path d="M21 17v2a2 2 0 0 1-2 2h-2" /> <path d="M7 21H5a2 2 0 0 1-2-2v-2" /> <path d="M7 12h10" />"#,
        "maintenance": #"<path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.106-3.105c.32-.322.863-.22.983.218a6 6 0 0 1-8.259 7.057l-7.91 7.91a1 1 0 0 1-2.999-3l7.91-7.91a6 6 0 0 1 7.057-8.259c.438.12.54.662.219.984z" />"#,
        "settings": #"<path d="M14 17H5" /> <path d="M19 7h-9" /> <circle cx="17" cy="17" r="3" /> <circle cx="7" cy="7" r="3" />"#,
        "about": #"<circle cx="12" cy="12" r="10" /> <path d="M12 16v-4" /> <path d="M12 8h.01" />"#,
        "advanced": #"<path d="M2.97 12.92A2 2 0 0 0 2 14.63v3.24a2 2 0 0 0 .97 1.71l3 1.8a2 2 0 0 0 2.06 0L12 19v-5.5l-5-3z" /> <path d="m7 16.5-4.74-2.85" /> <path d="m7 16.5 5-3" /> <path d="M7 16.5v5.17" /> <path d="M12 13.5V19l3.97 2.38a2 2 0 0 0 2.06 0l3-1.8a2 2 0 0 0 .97-1.71v-3.24a2 2 0 0 0-.97-1.71L17 10.5z" /> <path d="m17 16.5-5-3" /> <path d="m17 16.5 4.74-2.85" /> <path d="M17 16.5v5.17" /> <path d="M7.97 4.42A2 2 0 0 0 7 6.13v4.37l5 3 5-3V6.13a2 2 0 0 0-.97-1.71l-3-1.8a2 2 0 0 0-2.06 0z" /> <path d="M12 8 7.26 5.15" /> <path d="m12 8 4.74-2.85" /> <path d="M12 13.5V8" />"#,
        "collapse": #"<rect width="18" height="18" x="3" y="3" rx="2" /> <path d="M9 3v18" />"#,
        "search": #"<path d="m21 21-4.34-4.34" /> <circle cx="11" cy="11" r="8" />"#,
    ]
    private static let images = shapes.compactMapValues { paths -> NSImage? in
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="76" height="76" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">"# + paths + "</svg>"
        return NSImage(data:Data(svg.utf8))
    }
    var body:some View {
        Group {
            if let icon=Self.images[key] {
                Image(nsImage:icon).renderingMode(.template).resizable()
            } else {
                Image(systemName:SectionTab(rawValue:key)?.symbol ?? "circle").resizable().scaledToFit()
            }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}

private struct RailButtonStyle:ButtonStyle {
    var active=false
    var height:CGFloat=38
    var dark=false
    func makeBody(configuration:Configuration) -> some View {
        Row(configuration:configuration,style:self)
    }
    private struct Row: View {
        let configuration:ButtonStyleConfiguration
        let style:RailButtonStyle
        @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
        var body: some View {
            configuration.label
                .padding(.horizontal,11)
                .frame(maxWidth:.infinity,minHeight:style.height,alignment:.leading)
                .contentShape(Rectangle())
                .background {
                    let shape=RoundedRectangle(cornerRadius:10,style:.continuous)
                    if style.active {
                        shape.fill(XeUI.selection)
                            .overlay(shape.strokeBorder(.white.opacity(style.dark ? 0.24 : 0.12)))
                            .shadow(color:XeUI.brand.opacity(style.dark ? 0.24 : 0.17),radius:3,y:2)
                    }
                }
                .overlay(alignment:.leading) {
                    if differentiate && style.active {
                        Capsule().fill(.white).frame(width:3,height:18).padding(.leading,4)
                            .allowsHitTesting(false)
                    }
                }
                .modifier(XePressFeedback(pressed:configuration.isPressed,radius:10))
        }
    }
}

private struct ToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.modifier(XePressFeedback(pressed:configuration.isPressed,radius:8))
    }
}

private struct DashboardDragRegion:NSViewRepresentable {
    final class DragView:NSView {
        override var mouseDownCanMoveWindow:Bool { true }
        override func mouseDown(with event:NSEvent) {
            if event.clickCount==2 { window?.performZoom(nil) }
            else { window?.performDrag(with:event) }
        }
    }
    func makeNSView(context:Context)->DragView { DragView() }
    func updateNSView(_ nsView:DragView,context:Context) {}
}

struct MainShell: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var ink: Color { XeUI.shade(chosenScheme,0x191e28,0xf2f5f9) }
    private var chosenScheme:ColorScheme { appearance=="system" ? scheme : appearance=="dark" ? .dark : .light }
    @Binding var lang: Lang
    @ObservedObject var center: ControlCenter
    @AppStorage("introComplete2") private var introduced = false
    @AppStorage("xe.engineeringMode") private var engineeringMode = XeMode.defaultEngineering
    @State private var suggestion:PowerProfile?
    @State private var collapsed=false
    private var settings:Bool { center.showingSettings }
    @AppStorage("xe.appearance") private var appearance="light"
    private var muted:Color { XeUI.shade(chosenScheme,0x576376,0xb5c1d1) }
    private var accent:Color { XeUI.accentInk(chosenScheme) }

    private func entry(_ key:String,_ name:String,active:Bool=false,
                       primary:Bool=false,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:12) {
                RailIcon(key:key,size:19)
                    .foregroundStyle(active ? .white : primary ? accent : muted)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius:6,style:.continuous)
                                .fill(.white.opacity(0.15)).padding(-3)
                        }
                    }
                Text(name).font(.system(size:14,weight:active ? .semibold : .regular))
                    .foregroundStyle(active ? .white : ink).lineLimit(1).minimumScaleFactor(0.84)
            }
        }.buttonStyle(RailButtonStyle(active:active,height:38,dark:chosenScheme == .dark))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func pages(_ items:[SectionTab]) -> some View {
        ForEach(items) { item in
            entry(item.rawValue,item.name(lang),active:!settings && item == center.tab,
                  primary:true) {
                center.tab=item
            }.accessibilityIdentifier("page."+item.rawValue)
             .help(item.name(lang)+"  "+SectionTab.shortcut(SectionTab.visible(engineering:engineeringMode).firstIndex(of:item) ?? 0))
        }
    }
    private var toggleRail:some View {
        let name=collapsed ? lang.t("显示侧边栏","Show sidebar") : lang.t("收起侧边栏","Hide sidebar")
        return Button { collapsed.toggle() } label:{
            RailIcon(key:"collapse",size:17).frame(width:30,height:30).contentShape(Rectangle())
        }.buttonStyle(ToolbarButtonStyle()).foregroundStyle(muted).help(name).accessibilityLabel(name)
            .keyboardShortcut("s",modifiers:[.control,.command])
    }
    private var rail:some View {
        VStack(spacing:0) {
            HStack { Spacer();toggleRail }.padding(.trailing,6).frame(height:57)
                .background(DashboardDragRegion())
            ScrollView(.vertical) {
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:10) {
                        XeBadge(side:41)
                        VStack(alignment:.leading,spacing:4) {
                            Text("XeControl").font(.system(size:17,weight:.semibold)).tracking(-0.45)
                            Text(center.snapshot.map { XeHost.current.isIntel ? intelCPUName($0.cpu) : $0.cpu } ?? XeHost.current.label)
                                .font(.system(size:11.5)).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }.padding(.horizontal,6).padding(.top,12).padding(.bottom,26)
                    VStack(spacing:4) { pages(SectionTab.consumerTabs) }
                    Rectangle().fill(XeUI.line(chosenScheme)).frame(height:1).padding(.horizontal,9).padding(.vertical,15)
                    Button { engineeringMode.toggle() } label:{
                        HStack(spacing:12) {
                            RailIcon(key:"advanced",size:19).foregroundStyle(engineeringMode ? accent : muted)
                            Text(lang.t("高级工具","Advanced tools")).font(.system(size:14,weight:.medium)).foregroundStyle(ink)
                            Spacer(minLength:0)
                            Image(systemName:engineeringMode ? "chevron.down" : "chevron.right")
                                .font(.system(size:11,weight:.semibold)).accessibilityHidden(true)
                        }.foregroundStyle(muted)
                    }.buttonStyle(RailButtonStyle(dark:chosenScheme == .dark))
                        .accessibilityValue(engineeringMode ? lang.t("已展开","Expanded") : lang.t("已收起","Collapsed"))
                        .help(lang.t("展开或收起高级工具  ⌥⌘E","Toggle advanced tools  ⌥⌘E"))
                    if engineeringMode {
                        VStack(spacing:4) {
                            pages(SectionTab.labTabs)
                        }
                    }
                }.background(XeScrollEdge().frame(width:0,height:0))
            }
            VStack(alignment:.leading,spacing:4) {
                RecordingStatus(lang:lang,history:center.history) { center.tab = .performance }
                entry("settings",lang.t("设置","Settings"),active:settings) { center.showingSettings=true }
                entry("about",lang.t("关于 XeControl","About XeControl")) {
                    center.panel = .about
                }
            }.padding(.top,10).padding(.bottom,14)
                .overlay(alignment:.top) { Divider().padding(.horizontal,9) }
        }
        .padding(.horizontal,13).frame(width:212).foregroundStyle(ink)
        .background(LinearGradient(colors:[XeUI.shade(chosenScheme,0xe7effc,0x202d40),
            XeUI.shade(chosenScheme,0xeff2f8,0x20242b),XeUI.shade(chosenScheme,0xe9eef7,0x1e242e)],
            startPoint:.topLeading,endPoint:.bottomTrailing))
        .overlay(alignment:.trailing){ Rectangle().fill(XeUI.line(chosenScheme)).frame(width:1) }
    }

    @ViewBuilder private var page: some View {
        switch center.tab.resolved(engineering:engineeringMode) {
        case .diagnostics, .overview, .devices, .bench:
            ScrollViewReader { proxy in
                OverviewTab(lang:lang, center:center, introduced:$introduced, engineeringMode:engineeringMode)
                    .onChange(of:center.revealCheckup,initial:true) { _, reveal in
                        guard reveal else { return }
                        center.revealCheckup = false
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) {
                            proxy.scrollTo("checkup-results",anchor:.top)
                        }
                    }
            }
        case .performance:
            PerformancePage(lang:lang, history:center.history, topology:center.schedule, navigate:{ center.tab = $0 }, center:center, suggestion:$suggestion, engineeringMode:true)
        case .enhance:
            XePage {
                ThermalCard(lang:lang, history:center.history)
                PowerProfileCard(session:center.power,refresh:{center.refresh(lang)},lang:lang,suggestion:$suggestion)
                if center.snapshot?.limit != nil { StrategyCard(lang:lang,suggestion:$suggestion) }
            }
        case .graphics: EnhanceTab(lang:lang, engineeringMode:true)
        case .hub, .connections: LanDisplayPage(lang:lang)
        case .workshop:
            EFIManagerView(lang:lang,selection:center.efi,manager:center.maintenance,
                           checking:center.checking,power:center.power,history:center.history)
        case .maintenance: MaintenancePage(lang:lang,center:center,manager:center.maintenance,history:center.history,power:center.power)
        }
    }

    var body: some View {
        HStack(spacing:0) {
            if !collapsed { rail }
            VStack(spacing:0) {
                HStack(spacing:12) {
                    if collapsed { toggleRail.padding(.leading,62) }
                    Text(settings ? lang.t("设置","Settings") : center.tab.name(lang))
                        .font(.system(size:23,weight:.bold)).tracking(-0.55)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { center.panel = .guide } label: {
                        HStack(spacing:7) {
                            Image(systemName:"cpu").font(.system(size:15,weight:.medium))
                                .frame(width:16).foregroundStyle(accent).accessibilityHidden(true)
                            Text(XeHost.current.label).font(.system(size:12.5,weight:.semibold))
                        }.padding(.horizontal,13).frame(height:31)
                            .background(XeUI.card(chosenScheme),in:RoundedRectangle(cornerRadius:8))
                            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(XeUI.line(chosenScheme)))
                    }.keyboardShortcut("k").help(lang.t("本机能力  ⌘K","Features  ⌘K"))
                        .accessibilityLabel(lang.t("本机能力","Features") + " · " + XeHost.current.label)
                    Button { center.panel = .actions } label: {
                        RailIcon(key:"search",size:17).foregroundStyle(ink).frame(width:30,height:30)
                            .background(XeUI.card(chosenScheme),in:RoundedRectangle(cornerRadius:8))
                            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(XeUI.line(chosenScheme)))
                            .contentShape(Rectangle())
                    }.keyboardShortcut("j").help(lang.t("查找操作与问题  ⌘J","Find actions and issues  ⌘J"))
                        .accessibilityLabel(lang.t("搜索","Search"))
                }.buttonStyle(ToolbarButtonStyle()).foregroundStyle(ink).frame(maxWidth:XeUI.contentMaxWidth).frame(height:82)
                    .padding(.horizontal,XeUI.pagePadding).frame(maxWidth:.infinity).background(DashboardDragRegion())
                ScreenInvitation(lang:lang)
                if settings { PreferencesPane(lang:$lang,embedded:true,center:center) }
                else {
                    FollowUpBar(center:center,lang:lang)
                    page.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            .background(XeUI.canvas(chosenScheme).ignoresSafeArea())
            .environment(\.colorScheme,chosenScheme)

            .background {
                HStack {
                    if !settings && [.overview,.graphics].contains(center.tab) {
                        Button("Refresh") {
                            switch center.tab {
                            case .graphics: NotificationCenter.default.post(name:DisplaySummary.refresh,object:nil)
                            default: center.refresh(lang,remember:true)
                            }
                        }.keyboardShortcut("r")
                    }
                    Button("Back") { center.navigation.back() }.keyboardShortcut("[").disabled(center.navigation.previous.isEmpty)
                    Button("Forward") { center.navigation.forward() }.keyboardShortcut("]").disabled(center.navigation.next.isEmpty)
                }.frame(width:0,height:0).opacity(0).accessibilityHidden(true)
            }
        }
        .ignoresSafeArea(.container,edges:.top)
        .environment(\.colorScheme,appearance=="system" ? scheme : appearance=="dark" ? .dark : .light)
        .tint(XeUI.brand)
        .disclosureGroupStyle(XeDisclosure())
        .preferredColorScheme(appearance=="system" ? nil : appearance=="dark" ? .dark : .light)
        .onChange(of:center.tab) { _,_ in center.showingSettings=false }
        .sheet(item:$center.panel) { route in
            switch route {
            case .about: AboutXeControl(lang:lang)
            case .releaseNotes: ReleaseNotes(lang:lang,offer:LoginStartup.hasUnreadNotes() && LoginStartup.shouldOffer(status:LoginStartup.statusName))
            case .engineering, .media:
                EngineeringTests(lang:lang,center:center,media:route == .media)
            case .guide:
                CapabilityView(lang:lang,timedOut:center.mediaTimeout) { target in
                    if target == .bench { center.openHardwareChecks(media:true) }
                    else {
                        center.panel = nil
                        if let target { center.tab = target }
                    }
                }
            case .actions:
                ActionSearch(center:center,history:center.history,lang:lang)
            case .lastSession:
                if let latest = center.history.records.first {
                    WorkloadReview(lang:lang,history:center.history,selected:latest,navigate:{ center.tab = $0 })
                } else {
                    Button(lang.t("关闭","Close")) { center.panel = nil }.padding()
                }
            }
        }
        .onChange(of:lang) { _, next in
            center.finishGuidance()
            center.report = nil
            center.refresh(next)
        }
        .onChange(of:engineeringMode) { _, next in
            center.navigation.restrict(to: SectionTab.visible(engineering:next))
            if let item = center.followUp, item.topic.destination.resolved(engineering:next) != center.tab { center.finishGuidance() }
        }
        .task { center.refresh(lang) }
        .background(ObservationLease(center:center,lang:lang))
    }
}

// Hidden windows may stay mounted. Menus and recordings keep separate leases.
private struct ObservationLease: NSViewRepresentable {
    let center: ControlCenter
    let lang: Lang
    func makeNSView(context: Context) -> Observer { Observer(center,lang) }
    func updateNSView(_ view: Observer, context: Context) { view.lang = lang }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.detach() }

    final class Observer: NSView {
        private weak var center: ControlCenter?
        private var reports: Task<Void,Never>?
        private var attached = false
        private var lastRead = ContinuousClock.now
        var lang: Lang
        init(_ center: ControlCenter, _ lang: Lang) {
            self.center = center
            self.lang = lang
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(sync),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            sync()
        }
        @objc private func sync() {
            let visible = window?.occlusionState.contains(.visible) == true
            guard visible != attached else { return }
            attached = visible
            if attached {
                center?.history.attach()
                reports = Task { [weak self] in
                    while !Task.isCancelled, let deadline = self?.lastRead.advanced(by:.seconds(60)) {
                        do { try await Task.sleep(until:deadline, clock:.continuous) } catch { return }
                        guard let self, self.attached, let center = self.center, !Task.isCancelled else { return }
                        self.lastRead = .now
                        await center.refreshReports(self.lang)
                    }
                }
            } else { stop() }
        }
        private func stop() {
            reports?.cancel()
            reports = nil
            center?.history.detach()
        }
        func detach() {
            NotificationCenter.default.removeObserver(self)
            if attached { stop(); attached = false }
        }
    }
}
