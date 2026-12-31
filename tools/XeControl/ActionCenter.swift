import SwiftUI
import AppKit

// Collapse only related evidence. Storage results retain their individual rows.
// No group is marked resolved by hiding, delaying or acknowledging its evidence.
struct ReviewAction: Identifiable {
    let id: Topic
    let evidence: [Finding]
    var primary: Finding { evidence[0] }
    var state: Verdict { primary.state }
    static func groups(_ report:Checkup, timedOut:Bool) -> [Self] {
        var items = report.results.filter(\.needsReview)
        if timedOut {
            let t = report.language.t
            items.insert(Finding(.hold,.issue,t("本次会话超时","Session timeout"),
                t("媒体任务未按时完成，保护仍生效。","A media task timed out. The hold remains active.")),at:0)
        }
        let sorted = items.enumerated().sorted { a,b in
            a.element.state == b.element.state ? a.offset < b.offset : a.element.state.rawValue < b.element.state.rawValue
        }.map(\.element)
        var keys = [Topic](), byTopic = [Topic:[Finding]]()
        for item in sorted {
            let key:Topic = item.topic == .resets ? .hold : item.topic
            if byTopic[key] == nil { keys.append(key) }
            byTopic[key,default:[]].append(item)
        }
        return keys.compactMap { k in byTopic[k].map { Self(id:k,evidence:$0) } }
    }
    func heading(_ l:Lang) -> String {
        switch id {
        case .hold, .resets:
            evidence.contains(where: { $0.topic == .hold }) ? l.t("视频硬件测试已暂停","Hardware video tests paused") : l.t("核对图形重启记录","Review GPU restart history")
        case .archive: l.t("着色器缓存需要核实","Check shader caching")
        case .storage: l.t("核对磁盘维护状态","Review drive maintenance")
        case .driver: l.t("核对图形驱动配置","Check graphics drivers")
        case .budget: l.t("检查共享显存预算","Check shared memory budget")
        default: primary.title
        }
    }
    func advice(_ l:Lang) -> String {
        let t = l.t
        switch id {
        case .hold, .resets:
            if evidence.contains(where:{ $0.topic == .resets && $0.state != .unknown }) {
                return t("图形报告有变化。先保存工作，在体检中区分新建与旧报告更新，再到控制台核对故障时间。",
                         "GPU reports changed. Save your work. Check which files are new or updated, then confirm the incident time in Console.")
            }
            if !evidence.contains(where: { $0.topic == .hold }) { return primary.detail }
            return t("暂时不要运行视频测试。可先查看组件和报告，复查不会解除保护。",
                     "Keep video tests paused. Inspect components and reports. Rechecking leaves protection in place.")
        case .archive:
            return t("发现旧版组件，无法确认是否能复用编译结果。普通图形功能仍可独立检查，先保留现有文件。",
                     "An older component leaves cache reuse unverified. Check graphics separately and keep existing files.")
        case .storage:
            return id.instruction(l)
        case .heat where primary.state != .unknown:
            return id.instruction(l)
        default: return primary.detail
        }
    }
}

@MainActor extension ControlCenter {
    var actions:[ReviewAction] {
        report.map { ReviewAction.groups($0,timedOut:XeHost.current.isIntel && mediaTimeout) } ?? []
    }
    func follow(_ id:Topic) {
        guard !checking, let action = actions.first(where:{$0.id == id}) else { return }
        performAction(action.primary)
    }

    func openHardwareChecks(media:Bool = false) {
        finishGuidance()
        panel = media && XeHost.current.isIntel ? .media : .engineering
    }

    func performAction(_ item: Finding) {
        guard !checking, item.actionLabel(.en) != nil else { return }
        switch item.topic {
        case .hold, .firmware, .media: openHardwareChecks(media:true)
        case .audio:
            panel = nil
            NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
        case .storage, .resets, .wireless:
            panel = nil
            if item.topic == .wireless {
                NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.wifi-settings-extension")!)
            } else {
                let app = item.topic == .storage ? "System Information" : "Console"
                NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Utilities/\(app).app"))
            }
        default:
            investigate(item)
            if item.topic == .heat || item.topic == .power { focusPower = true }
        }
    }
}

extension Finding {
    func actionLabel(_ lang: Lang) -> String? {
        guard needsReview else { return nil }
        let t = lang.t
        switch topic {
        case .heat where state != .unknown: return t("降低发热","Reduce heat")
        case .power: return t("查看电源选项","View power options")
        case .memory where state != .unknown: return t("查看内存占用","View memory use")
        case .storage: return t("打开系统信息","Open System Information")
        case .audio: return t("声音设置","Sound Settings")
        case .media: return t("核对组件","Check components")
        case .wireless: return t("检查 Wi-Fi","Check Wi-Fi")
        case .resets: return t("打开控制台","Open Console")
        case .driver, .hfi: return t("检查启动配置","Inspect boot configuration")
        case .budget: return t("查看显存预算","View memory budget")
        case .metal: return t("查看图形设备","View graphics devices")
        case .hold, .firmware: return t("查看媒体保护","View media hold")
        default: return nil
        }
    }
}

struct FindingAction: View {
    let item: Finding
    @ObservedObject var center: ControlCenter
    let lang: Lang
    var body: some View {
        if let title = item.actionLabel(lang) {
            Button(title) { center.performAction(item) }
                .disabled(center.checking).help(item.topic.instruction(lang))
        }
    }
}

struct DiagnosticsPage: View {
    let lang: Lang
    @ObservedObject var center: ControlCenter
    var engineeringMode: Bool = XeMode.defaultEngineering
    @State private var expanded: Int?
    @State private var showOther = false
    @State private var past = false
    @State private var confirm = false
    @State private var assistant = false

    var body: some View {
        if let report = center.report {
            let indices = report.results.indices
            let pending = indices.filter { report.results[$0].needsReview }.sorted {
                report.results[$0].state.rawValue < report.results[$1].state.rawValue
            }
            let other = indices.filter { !report.results[$0].needsReview }
            let passed = other.filter { report.results[$0].state == .good }.count
            let skipped = other.count - passed
            VStack(alignment: .leading, spacing: 0) {
                header(report, count: pending.count)
                if let diff = center.comparison {
                    Text(diff.text(lang)).foregroundStyle(.secondary).padding(.bottom, 8)
                }
                ForEach(pending, id: \.self) { index in
                    Divider()
                    row(report.results[index], index: index, history: report.gpuHistory)
                }
                if !other.isEmpty {
                    Divider()
                    DisclosureGroup(isExpanded: $showOther) {
                        ForEach(other, id: \.self) { index in
                            Divider()
                            row(report.results[index], index: index, history: report.gpuHistory)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Text(pending.isEmpty ? lang.t("全部检查","All checks") : lang.t("其余检查", "Other checks")).fontWeight(.medium)
                            Spacer()
                            if passed > 0 {
                                Label(lang.t("\(passed) 项通过", "\(passed) passed"), systemImage: "checkmark.circle")
                            }
                            if skipped > 0 {
                                Label(lang.t("\(skipped) 项不适用", "\(skipped) N/A"), systemImage: "minus.circle")
                            }
                        }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .frame(minHeight: 28).contentShape(Rectangle())
                    }.padding(.top, 10)
                }
            }
            .xeCardSurface()
            .id("checkup-results")
            .onChange(of: report.date) { expanded = nil }
            .sheet(isPresented: $assistant) { X86AssistantSheet(lang: lang, report: report) }
        }
    }

    private func header(_ report: Checkup, count: Int) -> some View {
        let t = lang.t
        return HStack(spacing: 13) {
            Image(systemName: count > 0 ? "list.bullet.clipboard" : "checkmark.circle")
                .font(.system(size: 18, weight: .medium)).foregroundStyle(XeUI.brand)
                .frame(width: 34, height: 34)
                .background(XeUI.brand.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(t("体检结果", "Checkup results")).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(report.date.formatted(date: .omitted, time: .standard) + " · " +
                    t("\(report.results.count) 项，\(count) 项需留意", "\(report.results.count) checks, \(count) to review"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { past.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
                .buttonStyle(.plain)
                .accessibilityLabel(t("体检历史", "Check history"))
                .help(t("体检历史", "Check history"))
                .popover(isPresented: $past) {
                    VStack(alignment: .leading, spacing: 8) {
                        if center.timeline.isEmpty { Text(t("尚未手动体检", "No manual checks yet")) }
                        ForEach(center.timeline.prefix(20)) { item in
                            let total = (item.flagged ?? 0) + (item.pending ?? 0)
                            Text(item.date.formatted() + " · " + t("需留意 \(total)", "Review \(total)"))
                        }
                        if !center.timeline.isEmpty {
                            Button(t("清除记录", "Clear history")) { confirm = true }
                                .confirmationDialog(t("清除体检历史？", "Clear history?"), isPresented: $confirm) {
                                    Button(t("清除", "Clear"), role: .destructive) { center.clear() }
                                }
                        }
                    }.padding()
                }
            Button(t("导出报告", "Export report")) { assistant = true }.buttonStyle(.bordered)
        }.padding(.bottom, 15)
    }

    private func row(_ item: Finding, index: Int, history: GPUHistory?) -> some View {
        let open = expanded == index
        let detail = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let advice = item.topic.instruction(lang)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { expanded = open ? nil : index } label: {
                    HStack(spacing: 13) {
                        Image(systemName: item.state == .good ? "checkmark.circle" : item.state.icon)
                            .foregroundStyle(item.state.color).font(.system(size: 16)).frame(width: 18)
                            .accessibilityLabel(item.state.label(lang))
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(item.title).fontWeight(.medium)
                                if item.needsReview {
                                    Text(item.state.label(lang)).font(.caption.weight(.medium))
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(item.state.color.opacity(0.13), in: Capsule())
                                        .fixedSize().accessibilityHidden(true)
                                }
                            }
                            if !open && !detail.isEmpty && detail != item.title {
                                Text(detail).font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(item.needsReview ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                                    .help(detail)
                            }
                        }
                        Spacer(minLength: 6)
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(open ? lang.t("已展开", "Expanded") : lang.t("已收起", "Collapsed"))
                .accessibilityHint(open ? lang.t("收起明细", "Hide details") : lang.t("展开明细", "Show details"))
                FindingAction(item: item, center: center, lang: lang)
                    .buttonStyle(.bordered).fixedSize()
            }.padding(.vertical, 12)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    if !detail.isEmpty && detail != item.title {
                        Text(detail).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if item.topic == .resets, let history {
                        GPUReportTimeline(window: history, lang: lang)
                    }
                    if item.needsReview && advice != item.title && !detail.contains(advice) {
                        Text(advice).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 31).padding(.bottom, 14)
            }
        }
    }
}

enum LocalAction:Hashable {
    case page(SectionTab), review(Topic), checkup, hardware, features, latest, recording, record(Workload)
}

struct ActionEntry:Identifiable {
    let id:LocalAction
    let symbol,title,detail,terms:String
    func matches(_ input:String) -> Bool {
        let all = [title,detail,terms].joined(separator:" ").folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:.current)
        return input.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:.current)
            .split(whereSeparator:\.isWhitespace).allSatisfy { all.contains($0) }
    }
    static func catalog(_ lang:Lang, issues:[ReviewAction], recording:Bool, latest:SessionSummary?,
                        engineering:Bool = XeMode.defaultEngineering, host:XeHost = .current) -> [Self] {
        let t = lang.t
        var rows = [Self]()
        func add(_ id:LocalAction,_ icon:String,_ title:String,_ note:String,_ aliases:String) {
            rows.append(Self(id:id,symbol:icon,title:title,detail:note,terms:aliases))
        }
        if recording {
            add(.recording,"record.circle",t("回到正在记录的任务","Return to recording"),t("查看采样或保存诊断","Check samples or save your session"),"记录 继续 保存 暂停 recording resume save")
        }
        add(.checkup,"stethoscope",t("运行一次只读体检","Run a read-only check"),"⌘D","诊断 检查 异常 扫描 健康 checkup health diagnostics")
        add(.hardware,"checklist",t("深度工程测试","Engineering tests"),
            t("选择测试项目，手动开始","Choose a test and start it manually"),
            "磁盘 硬盘 存储 空间 读回 刷新率 屏幕卡顿 睡眠 唤醒 apfs ssd storage disk hz refresh sleep wake" +
            (host.isIntel ? " 视频 编码 解码 保护 媒体 gpu reset vcs0 hevc av1 codec video" : ""))
        add(.features,"list.bullet.rectangle",t("查看本机能力与配置","Features and setup"),"⌘K","指南 功能 配置 安装 setup capabilities" + (host.isIntel ? " ccs 显存压缩" : ""))
        if engineering, let latest {
            add(.latest,"clock.arrow.circlepath",t("查看上次负载诊断","Review last session"),latest.workload.name(lang)+" · "+latest.id.formatted(date:.abbreviated,time:.shortened),"历史 上次 复测 能耗 对比 比较 recent retest energy comparison")
        }
        for issue in issues {
            guard let action = issue.primary.actionLabel(lang) else { continue }
            add(.review(issue.id),issue.state.icon,issue.heading(lang),action,
                issue.evidence.map(\.title).joined(separator:" ")+" "+issue.advice(lang)+" "+issue.heading(.en)+" "+issue.heading(.zh))
        }
        let synonyms:[SectionTab:String] = [
            .hub:"多端互联 局域网 屏幕共享 副屏 扩展 连接 接收 接力 外设 蓝牙 隔空投送 互通 continuity usb bluetooth airdrop lan share mirror peer device hub",
            .overview:"硬件 配置 总览 系统 信息 hardware specs trim",
            .performance:"应用分析 应用监控 睡眠 唤醒 usb sleep wake 进程 读写 process app inspection 慢 卡顿 曲线 内存 压力 温度 功耗 电量 省电 低电量 降频 降温 发热 散热 电源 安静 档位 cpu gpu 实时 趋势 任务 监控 lag slow memory usage chart low power thermal pl1",
            .graphics:"分辨率 亮度 调光 黑屏 色彩 metal ddc resolution display brightness",
            .workshop:"配置 启动 引导 回滚 备份 显存 预算 驱动 efi opencore plist boot backup vram",
            .maintenance:"基线 恢复 备份 还原 撤销 设置 演练 变化 maintenance baseline recovery restore undo backup drill",
            .diagnostics:"异常 报告 诊断 时间线 体检 日志 report checkup logs"
        ]
        for (i,page) in SectionTab.visible(engineering:engineering,host:host).enumerated() {
            var aliases = synonyms[page] ?? ""
            if host.isIntel && page == .performance { aliases += " 调度 显存 hfi scheduling" }
            if host.isIntel && page == .graphics { aliases += " 缓存 显存 shader" }
            add(.page(page),page.symbol,page.displayName(lang,engineering:engineering),SectionTab.shortcut(i),
                page.name(.zh)+" "+page.name(.en)+" "+aliases)
        }
        if engineering && !recording {
            for task in Workload.allCases {
                add(.record(task),"record.circle",t("准备记录 · ","Prepare session · ")+task.name(lang),
                    t("选择类型，手动开始","Choose the type, then start manually"),
                    task.name(.zh)+" "+task.name(.en)+" 负载记录 工作 采样 录制 record workload sample" + (task == .browser ? " electron 网页 浏览" : task == .images ? " batch 批处理 图片" : ""))
            }
        }
        return rows
    }
}

@MainActor extension ControlCenter {
    func perform(_ id:LocalAction,_ lang:Lang) {
        switch id {
        case .page(let page): panel = nil; tab = page
        case .review(let key): follow(key)
        case .checkup: panel = nil; refresh(lang,open:true,remember:true)
        case .hardware: openHardwareChecks()
        case .features: panel = .guide
        case .latest:
            guard !history.records.isEmpty else { return }
            panel = .lastSession
        case .recording: panel = nil; tab = .performance
        case .record(let type):
            if history.start == nil { history.workload = type }
            panel = nil
            tab = .performance
        }
    }
}

struct ActionSearch:View {
    @ObservedObject var center:ControlCenter
    @ObservedObject var history:TrendHistory
    let lang:Lang
    @State var search = ""
    @State private var selection:LocalAction?
    @FocusState private var typing:Bool
    private var results:[ActionEntry] {
        ActionEntry.catalog(lang,issues:center.actions,recording:history.start != nil,latest:history.records.first,engineering:center.engineering)
            .filter { $0.matches(search) }
    }
    var body:some View {
        let t = lang.t
        let entries = results
        let current = entries.first(where:{$0.id == selection}) ?? entries.first
        VStack(spacing:0) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(t("查找操作，例如卡顿、唤醒、显存","Find actions, like lag, wake or memory"),text:$search)
                    .textFieldStyle(.plain).font(.title3).focused($typing)
                    .onSubmit { if let current { center.perform(current.id,lang) } }
                    .onKeyPress(.downArrow) { move(1,entries); return .handled }
                    .onKeyPress(.upArrow) { move(-1,entries); return .handled }
                    .onChange(of:search) { selection = entries.first?.id }
                if !search.isEmpty {
                    Button { search = ""; typing = true } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                        .accessibilityLabel(t("清空搜索","Clear search"))
                }
                Button(t("取消","Cancel")) { center.panel = nil }.keyboardShortcut(.cancelAction)
            }.padding(17)
            Divider()
            if entries.isEmpty {
                ContentUnavailableView.search(text:search).frame(maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(entries) { row in
                                let chosen = current?.id == row.id
                                Button { center.perform(row.id,lang) } label: {
                                    HStack(spacing:12) {
                                        Image(systemName:row.symbol).frame(width:22)
                                        Text(row.title).font(.body.weight(.medium))
                                        Spacer()
                                        Text(row.detail).font(.callout).opacity(0.85)
                                    }.padding(.horizontal,12).frame(height:39)
                                        .foregroundStyle(chosen ? Color.white : Color.primary)
                                        .background(chosen ? Color.accentColor : .clear,in:RoundedRectangle(cornerRadius:8))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(row.id)
                                    .disabled(isChecking(row.id)).accessibilityAddTraits(chosen ? .isSelected : [])
                            }
                        }.padding(9)
                    }.onChange(of:current?.id) { _,new in if let new { proxy.scrollTo(new) } }
                }
            }
            Divider()
            HStack {
                Text(t("↑ ↓ 选择   ↩ 打开   Esc 关闭","↑ ↓ Select   ↩ Open   Esc Close"))
                Spacer()
                Text(t("仅在本机查找","Local search"))
            }.font(.caption).foregroundStyle(.secondary).padding(12)
        }.frame(width:610,height:448).onAppear { typing = true }
    }
    private func isChecking(_ id:LocalAction) -> Bool {
        if case .review = id { return center.checking }
        return false
    }
    private func move(_ delta:Int,_ rows:[ActionEntry]) {
        guard !rows.isEmpty else { return }
        let offset = rows.firstIndex { $0.id == selection } ?? 0
        selection = rows[(offset + delta + rows.count) % rows.count].id
    }
}
