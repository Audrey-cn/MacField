import SwiftUI

extension CapabilityState {
    var tint: Color {
        switch self {
        case .available: .green
        case .setup: .blue
        case .check: .orange
        case .paused: .red
        case .unsupported: .secondary
        }
    }
    var symbol: String {
        switch self {
        case .available: "checkmark.circle.fill"
        case .setup: "slider.horizontal.3"
        case .check: "questionmark.circle"
        case .paused: "pause.circle.fill"
        case .unsupported: "minus.circle"
        }
    }
}

extension Capability {
    func matches(_ query:String, review:Bool, language:Lang, pendingDDC:Bool = false) -> Bool {
        if review && (state == .available || state == .unsupported || (pendingDDC && id == "ddc")) { return false }
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return term.isEmpty || [title,id,state.label(language),evidence,instructions].contains {
            $0.localizedCaseInsensitiveContains(term)
        }
    }
}

struct CapabilityView: View {
    @AppStorage("xe.engineeringMode") private var engineering = XeMode.defaultEngineering
    @State private var query = ""
    @State private var review = false
    @FocusState private var searchFocus:Bool
    let lang: Lang
    let timedOut: Bool
    let close: (SectionTab?) -> Void
    @State private var facts: CapabilityFacts? = nil
    private let selected = State(initialValue: "")
    private let copied = State(initialValue: false)

    private func detail(_ item: Capability) -> some View {
        let t = lang.t
        return VStack(alignment:.leading,spacing:15) {
            HStack {
                Image(systemName:item.symbol).font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                Text(item.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            Label(item.state.label(lang),systemImage:item.state.symbol)
                .font(.callout.weight(.medium)).foregroundStyle(item.state.tint)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    Label(t("本机检测结果","Detected on this Mac"),systemImage:"desktopcomputer").font(.headline)
                    Text(item.evidence).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Divider()
                    Label(t("使用与配置","How to use or configure"),systemImage:"list.number").font(.headline)
                    Text(item.instructions).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.id(item.id)
            HStack {
                Button {
                    copyToClipboard([item.title,item.evidence,item.instructions].joined(separator:"\n"))
                    copied.wrappedValue = true
                } label: {
                    Label(copied.wrappedValue ? t("已复制","Copied") : t("复制说明","Copy"),systemImage:"doc.on.doc")
                }
                if item.state != .unsupported, let key = item.destination, let tab = SectionTab(rawValue:key) {
                    let target = tab.resolved(engineering:engineering)
                    if tab == .bench {
                        Button(t("深度工程测试","Engineering tests")) { close(.bench) }
                    } else if target == tab {
                        Button(target.displayName(lang,engineering:engineering)) { close(target) }
                    } else {
                        Text(t("展开高级工具后可前往","Expand Advanced tools to open") + " “" + tab.name(lang) + "”")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if item.id == "media" && item.state != .unsupported {
                    Button(t("本机概览","Overview")) { close(.overview) }
                }
            }
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
    var body: some View {
        let t = lang.t
        let items = facts?.items(lang) ?? []
        let pending = facts?.readingDDC == true
        let reviewItems = items.filter {
            $0.matches(query,review:true,language:lang,pendingDDC:pending)
        }
        let rows = review ? reviewItems : items.filter { $0.matches(query,review:false,language:lang) }
        let reviewCount = reviewItems.count
        let active = rows.first(where: { $0.id == selected.wrappedValue }) ?? rows.first
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(t("本机能力","Features on this Mac")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(t("仅检测当前环境。选择功能查看依据与下一步。","Read-only scan. Select a feature to see evidence and next steps."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if facts == nil {
                ProgressView(t("正在检查驱动、传感器和显示器…","Checking drivers, sensors and displays…"))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack {
                    TextField(t("搜索功能、接口或配置说明","Search features, interfaces or setup"),text:$query)
                        .textFieldStyle(.roundedBorder).focused($searchFocus)
                    Button { searchFocus = true } label: {
                        Label(t("查找","Find"),systemImage:"magnifyingglass")
                    }.keyboardShortcut("f").labelStyle(.iconOnly)
                    Toggle(t("只看待处理项 · \(reviewCount)","Needs review · \(reviewCount)"),isOn:$review).toggleStyle(.checkbox)
                }
                HStack(spacing:0) {
                    if rows.isEmpty {
                        ContentUnavailableView {
                            Label(query.isEmpty ? t("没有待处理项","Nothing to review") : t("没有匹配的功能","No matches"),systemImage:"magnifyingglass")
                        } actions: {
                            Button(t("显示全部功能","Show all features")) { query = ""; review = false }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    } else {
                        List(selection:Binding<String?>(get:{active?.id},set:{ if let id = $0 { selected.wrappedValue = id } })) {
                            ForEach(rows) { item in
                                HStack(spacing:7) {
                                    Image(systemName:item.symbol).frame(width:19).accessibilityHidden(true)
                                    Text(item.title).fixedSize(horizontal:false,vertical:true)
                                    Spacer(minLength:2)
                                    Label(item.state.label(lang),systemImage:item.state.symbol)
                                        .font(.caption.weight(.medium)).fixedSize()
                                        .accessibilityLabel(item.state.label(lang))
                                }.frame(minHeight:31).accessibilityElement(children:.combine).tag(item.id)
                            }
                        }.listStyle(.inset).frame(width:303)
                        Divider()
                        if let item = active { detail(item) }
                    }
                }.onChange(of:active?.id) { _,_ in copied.wrappedValue = false }
                .background(.background,in: RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.primary.opacity(0.08)))
            }
            HStack {
                Text(XeHost.current.label + "  ·  " + t("仅列出适用于本机的功能。","Showing features for this Mac."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(t("完成","Done")) { close(nil) }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:795,height:570)
        .onExitCommand {
            if !query.isEmpty { query = "" } else { close(nil) }
        }
        .task(id:timedOut) {
            facts = nil
            var scan = await Task.detached { CapabilityFacts.capture(timedOut:timedOut,deferDDC:true) }.value
            guard !Task.isCancelled else { return }
            facts = scan
            if selected.wrappedValue.isEmpty {
                selected.wrappedValue = Capability.initialSelection(scan.items(lang))
            }
            copied.wrappedValue = false
            guard scan.readingDDC, let report = await Brightness.readInBackground(), !Task.isCancelled else { return }
            scan.applyDDC(report)
            facts = scan
        }
    }
}
