import SwiftUI
import CryptoKit

// Deliberately excludes paths, app rules, media holds, hardware settings and history.
struct InterfaceSettings: Codable, Equatable {
    let language, launch, readout: String
    let seconds: Int
    let introduced: Bool
    let menuBarReadout: String?
    private(set) var menuInPanel: Bool?
    // nil is a legacy backup. An empty string records an absent preference.
    private(set) var metricOrder: String?

    var valid: Bool {
        if let order = metricOrder, !order.isEmpty {
            guard order != "icon", SectionTab.readout(order,host:.intel) == order else { return false }
        }
        if let bar = menuBarReadout, bar != "icon" {
            guard SectionTab.readout(bar,host:.intel) == bar,
                  Set(bar.split(separator:",")).isSubset(of:readout.split(separator:",")) else { return false }
        }
        return Lang(rawValue:language) != nil && SectionTab(rawValue:launch) != nil &&
        SectionTab.readout(readout,host:.intel)==readout && [60,180,300,900].contains(seconds)
    }
    init?(_ store: UserDefaults) {
        guard let language = (store.object(forKey:"interfaceLanguage") ?? Lang.systemDefault.rawValue) as? String,
              let launch = (store.object(forKey:"xe.launchPage") ?? "overview") as? String,
              let menu = (store.object(forKey:"xe.menuReadout") ?? "icon") as? String,
              let panel = (store.object(forKey:"xe.menuInPanel") ?? false) as? NSNumber,
              CFGetTypeID(panel) == CFBooleanGetTypeID(),
              store.object(forKey:"xe.menuBarReadout") == nil || store.object(forKey:"xe.menuBarReadout") is String,
              let order = (store.object(forKey:"xe.metricOrder") ?? "") as? String,
              let span = (store.object(forKey:"xe.span") ?? 60) as? NSNumber,
              CFGetTypeID(span) != CFBooleanGetTypeID(), span.doubleValue == Double(span.intValue),
              let intro = (store.object(forKey:"introComplete2") ?? false) as? NSNumber,
              CFGetTypeID(intro) == CFBooleanGetTypeID() else { return nil }
        self.language = language
        self.launch = launch
        readout = menu
        menuBarReadout = store.string(forKey:"xe.menuBarReadout")
        menuInPanel = panel.boolValue
        metricOrder = order
        seconds = span.intValue
        introduced = intro.boolValue
        guard valid else { return nil }
    }
    // Older backups omitted the panel switch and the order of inactive metrics.
    func resolvingLegacyPanel(_ current:InterfaceSettings) -> Self {
        var settings = self
        settings.menuInPanel = menuInPanel ?? current.menuInPanel
        settings.metricOrder = metricOrder ?? current.metricOrder
        return settings
    }
    fileprivate func apply(_ store:UserDefaults) {
        store.set(launch,forKey:"xe.launchPage")
        store.set(readout,forKey:"xe.menuReadout")
        if let metricOrder {
            if metricOrder.isEmpty {
                store.removeObject(forKey:"xe.metricOrder")
            } else {
                store.set(metricOrder,forKey:"xe.metricOrder")
            }
        }
        if let menuInPanel { store.set(menuInPanel,forKey:"xe.menuInPanel") }
        if let menuBarReadout {
            store.set(menuBarReadout,forKey:"xe.menuBarReadout")
        } else {
            store.removeObject(forKey:"xe.menuBarReadout")
        }
        store.set(seconds,forKey:"xe.span")
        store.set(introduced,forKey:"introComplete2")
        store.set(language,forKey:"interfaceLanguage")
    }
    func rows(_ l: Lang, includeMenuDetails: Bool = false) -> [String] {
        let t = l.t
        func labels(_ keys:String, empty:String) -> String {
            let options = Dictionary(uniqueKeysWithValues:SectionTab.readouts(l,host:.intel))
            let metrics = keys.split(separator:",").compactMap { options[String($0)] }
            return metrics.isEmpty ? empty : metrics.joined(separator:" · ")
        }
        let bar = menuBarReadout ?? (menuInPanel == true ? "icon" : readout)
        var values = [language,SectionTab(rawValue:launch)?.name(l) ?? "—",
                labels(readout,empty:t("无","None")), labels(bar,empty:t("仅图标","Icon only")),
                "\(seconds/60) " + t("分钟","min"),introduced ? t("隐藏","Hidden") : t("显示","Shown")]
        if includeMenuDetails {
            let order = MenuReadoutPreferences.order(readout,saved:metricOrder ?? "")
            let orderLabel = labels(order.joined(separator:","),empty:t("默认","Default"))
            values.append(metricOrder?.isEmpty == false ? orderLabel : t("默认 · ","Default · ") + orderLabel)
            if menuBarReadout == nil { values[3] += t("（自动）"," (Automatic)") }
            values.append(menuInPanel == true ? t("仅菜单","Menu only") : t("菜单及顶栏","Menu and bar"))
        }
        return values
    }
}

struct HealthPoint: Codable, Equatable {
    let date: Date
    let os: String
    let budget, watts, resets: Int?
    let hold, output: Bool?
    let screens, usb, freeGiB: Int?
    let states: [String:[Int]]
    let settings: InterfaceSettings

    init(_ report: Checkup, _ snapshot: SiliconSnapshot, _ gpu:GPUHistory?, _ preferences: InterfaceSettings, devices:PeripheralSnapshot? = nil, volume:BootVolume? = nil) {
        date = report.date
        os = snapshot.version.allSatisfy { $0.isNumber || $0 == "." } ? snapshot.version : "-"
        screens = devices?.screens?.count
        usb = devices?.usbHID
        output = devices?.outputAlive
        freeGiB = volume?.free.map { Int($0 >> 30) }
        budget = snapshot.budgetReading?.tgl == true ? snapshot.budgetReading?.metal : snapshot.working
        watts = snapshot.limit
        resets = gpu?.day
        hold = gpu?.hold
        states = Dictionary(grouping:report.results,by:{ $0.topic.rawValue })
            .mapValues { $0.map { $0.state.rawValue }.sorted() }
        settings = preferences
    }
    var valid:Bool {
        settings.valid && !states.isEmpty && os.count <= 40 &&
        os.allSatisfy { $0.isNumber || ".-".contains($0) } &&
        states.allSatisfy { key, values in Topic(rawValue:key) != nil && !values.isEmpty &&
            values.count < 256 && values.allSatisfy { Verdict(rawValue:$0) != nil } }
    }
    func changes(from old:Self) -> [Topic] {
        Topic.allCases.filter { states[$0.rawValue] != old.states[$0.rawValue] }
    }
    func status(_ topic:Topic,_ l:Lang) -> String {
        guard let values = states[topic.rawValue] else { return l.t("缺少读数","Missing") }
        return Verdict.allCases.compactMap { state in
            let n = values.filter { $0 == state.rawValue }.count
            return n == 0 ? nil : state.label(l) + (n == 1 ? "" : " ×\(n)")
        }.joined(separator:" · ")
    }
    func readings(_ l:Lang) -> [String] {
        [os,budget.map { "\($0) MiB" } ?? "—",watts.map { "\($0) W" } ?? "—",
         resets.map(String.init) ?? "—",hold.map { $0 ? l.t("已暂停","On") : l.t("无标记","No marker") } ?? "—",
         screens.map(String.init) ?? "—", usb.map(String.init) ?? "—",
         output.map { $0 ? l.t("可用","Available") : l.t("未就绪","Not ready") } ?? "—",
         freeGiB.map { "\($0) GiB" } ?? "—"]
    }
}

@MainActor final class MaintenanceStore: ObservableObject {
    struct Backup: Codable, Equatable {
        let date: Date
        let settings: InterfaceSettings
        init(_ settings:InterfaceSettings, date:Date = Date()) {
            self.settings = settings
            self.date = date
        }
    }
    struct Archive: Codable, Equatable {
        var backup, previous: Backup?
        var saved:Backup? { backup ?? point.map { Backup($0.settings,date:$0.date) } }
        var older:Backup? { backup != nil ? previous : prior.map { Backup($0.settings,date:$0.date) } }
        var point, prior: HealthPoint?
        var undo: InterfaceSettings?
        var pending: Change?
        struct Change: Codable, Equatable {
            let before, after: InterfaceSettings
        }
        var valid:Bool {
            saved != nil && backup?.settings.valid != false && previous?.settings.valid != false &&
            point?.valid != false && prior?.valid != false && undo?.valid != false &&
            pending?.before.valid != false && pending?.after.valid != false
        }
    }
    enum Operation { case save, previous, restore, undo }
    struct Preview: Identifiable {
        let id = UUID()
        let operation:Operation
        let archive:Archive
        let before, after:InterfaceSettings
        let proposed:HealthPoint?
    }
    static let key = "xe.maintenance.v1"
    private let store:UserDefaults
    @Published private(set) var archive = Archive()
    @Published private(set) var damaged = false
    @Published private(set) var outcome: Operation?
    @Published private(set) var failed = false
    @Published private(set) var drill: EFIInspector.Drill?
    @Published private(set) var drillMessage: String?
    @Published private(set) var job: Task<EFIInspector.Drill,Error>?
    private var receipt:Data?
    var current:InterfaceSettings? { InterfaceSettings(store) }

    private let write: (InterfaceSettings,UserDefaults) -> Void
    private var drillGeneration:UUID?
    private var drillLanguage:Lang?
    @Published private(set) var drillDate:Date?
    @Published private(set) var cleanupFailed = false
    func matches(_ selection:EFISelection,_ lang:Lang) -> Bool {
        selection.generation == drillGeneration && lang == drillLanguage
    }

    init(_ store:UserDefaults, write:((InterfaceSettings, UserDefaults) -> Void)? = nil) {
        self.write = write ?? { $0.apply($1) }
        self.store = store
        reload()
    }
    func reload() {
        damaged = false
        receipt = nil
        archive = Archive()
        outcome = nil
        guard store.object(forKey:Self.key) != nil else { return }
        guard let data = store.data(forKey:Self.key), data.count > 32, data.count <= 65536,
              Data(SHA256.hash(data:data.dropFirst(32))) == data.prefix(32),
              let parsed = try? JSONDecoder().decode(Archive.self,from:data.dropFirst(32)), parsed.valid
        else { damaged = true; return }
        archive = parsed
        receipt = data
        // If the app stopped after journaling, never overwrite preferences on launch.
        // Keep the old undo if writes never began, or offer the original state for recovery.
        if let change = parsed.pending {
            var reconciled = parsed
            reconciled.pending = nil
            let before = current.map { change.before.resolvingLegacyPanel($0) } ?? change.before
            if current != before { reconciled.undo = change.before }
            failed = true
            if !persist(reconciled) { damaged = true }
        }
    }
    func preview(_ operation:Operation, point:HealthPoint? = nil) -> Preview? {
        guard !damaged, let before = current else { return nil }
        let after: InterfaceSettings?
        switch operation {
        case .save:
            if let point {
                guard point.valid, point.settings == before, point != archive.point else { return nil }
            } else if archive.saved?.settings.resolvingLegacyPanel(before) == before { return nil }
            after = before
        case .previous:
            guard archive.older != nil else { return nil }
            after = before
        case .restore: after = archive.saved?.settings.resolvingLegacyPanel(before)
        case .undo: after = archive.undo?.resolvingLegacyPanel(before)
        }
        guard let after, after.valid else { return nil }
        if (operation == .restore || operation == .undo) && before == after { return nil }
        return Preview(operation:operation,archive:archive,before:before,after:after,proposed:point)
    }
    private func persist(_ value:Archive) -> Bool {
        guard value.valid, let bytes = try? JSONEncoder().encode(value), bytes.count <= 65504 else { return false }
        let sealed = Data(SHA256.hash(data:bytes)) + bytes
        store.set(sealed,forKey:Self.key)
        guard store.data(forKey:Self.key) == sealed else { return false }
        receipt = sealed
        archive = value
        return true
    }
    func perform(_ request:Preview, busy:Bool, history:TrendHistory) -> Bool {
        failed = true
        outcome = nil
        guard !busy, history.start == nil, job == nil, !damaged, archive == request.archive else { return false }
        guard store.data(forKey:Self.key) == receipt, (store.object(forKey:Self.key) == nil) == (receipt == nil) else {
            reload()
            return false
        }
        guard let fresh = preview(request.operation,point:request.proposed), fresh.before == request.before,
              fresh.after == request.after else { return false }
        var next = archive
        switch request.operation {
        case .save:
            if let point = request.proposed {
                next.prior = archive.point
                next.point = point
                next.backup = nil
                next.previous = nil
            } else {
                next.previous = archive.saved
                next.backup = Backup(request.before)
            }
        case .previous:
            if archive.backup == nil {
                next.point = archive.prior
                next.prior = archive.point
            } else {
                next.backup = archive.older
                next.previous = archive.saved
            }
        case .restore, .undo:
            var journal = archive
            journal.pending = Archive.Change(before:request.before,after:request.after)
            guard persist(journal) else { return false }
            write(request.after,store)
            next.undo = request.before
        }
        guard current == request.after, persist(next) else {
            if archive.pending != nil {
                request.before.apply(store)
                if current != request.before || !persist(request.archive) { damaged = true }
            }
            return false
        }
        if request.after.seconds != request.before.seconds { history.span = request.after.seconds }
        outcome = request.operation
        failed = false
        return true
    }

    func rehearse(_ selection:EFISelection,_ l:Lang) {
        guard job == nil, let url = selection.source else { return }
        let target = selection.target
        drillGeneration = selection.generation
        drillLanguage = l
        drillDate = Date()
        drill = nil
        drillMessage = nil
        let worker = Task.detached(priority:.utility) { try EFIInspector.rehearse(url,target:target,lang:l) }
        job = worker
        Task {
            defer { job = nil }
            do {
                let result = try await worker.value
                if matches(selection,l) {
                    selection.verifiedBackup = true
                    drill = result
                }
            }
            catch EFIInspector.DrillError.cleanup {
                cleanupFailed = true
            } catch is CancellationError {
                drillMessage = l.t("已取消，临时副本已清理。","Cancelled. Temporary copy removed.")
            } catch {
                drillMessage = l.t("无法完成验证。请检查目录权限、清单、文件完整性和临时磁盘空间，保留原件。","Verification incomplete. Keep the original and check permissions, manifest, files and free space.")
            }
        }
    }
}

struct MaintenancePage: View {
    let lang: Lang
    @ObservedObject var center: ControlCenter
    @ObservedObject var manager: MaintenanceStore
    @ObservedObject var history: TrendHistory
    @ObservedObject var power: PowerSession
    @State private var pending: MaintenanceStore.Preview?
    @AppStorage("interfaceLanguage") private var language = Lang.systemDefault
    @AppStorage("xe.menuReadout") private var menu = "icon"
    @AppStorage("xe.menuBarReadout") private var menuBar = "icon"
    @AppStorage("xe.menuInPanel") private var menuInPanel = false
    @AppStorage("xe.launchPage") private var launch = "overview"
    @AppStorage("xe.span") private var span = 60
    @AppStorage("introComplete2") private var intro = false

    private var locked:Bool { center.checking || power.busy || history.start != nil || manager.job != nil }
    private func t(_ zh:String,_ en:String) -> String { lang.t(zh,en) }
    private var preferenceNames:[String] {
        [t("语言","Language"),t("启动页","Launch page"),t("菜单指标","Menu metrics"),t("顶栏指标","Menu bar metrics"),t("曲线范围","Chart range"),t("入门指引","Getting started"),t("指标顺序","Metric order"),t("默认位置","Default placement")]
    }
    private func diffs(_ labels:[String],_ before:[String],_ after:[String],all:Bool = false) -> some View {
        ForEach(labels.indices,id:\.self) { i in
            if all || before[i] != after[i] {
                HStack(alignment:.firstTextBaseline,spacing:16) {
                    Text(labels[i]).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength:0)
                    if before[i] != after[i] {
                        Text(before[i]).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            .fixedSize(horizontal:false,vertical:true)
                        Image(systemName:"arrow.right").font(.callout).foregroundStyle(XeUI.brand)
                            .accessibilityLabel(t("改为","Changes to"))
                    }
                    Text(after[i]).fontWeight(.medium).monospacedDigit()
                        .multilineTextAlignment(.trailing).fixedSize(horizontal:false,vertical:true)
                }.accessibilityElement(children:.combine)
            }
        }
    }
    private func title(_ operation:MaintenanceStore.Operation) -> String {
        switch operation {
        case .save: manager.archive.saved == nil ? t("备份设置…","Back up settings…") : t("更新备份…","Update backup…")
        case .previous: t("切换到上一份…","Use previous backup…")
        case .restore: t("恢复设置…","Restore settings…")
        case .undo: t("撤销上次恢复…","Undo restore…")
        }
    }
    private func trigger(_ op:MaintenanceStore.Operation) -> some View {
        let request = manager.preview(op)
        return Button(title(op)) { pending = request }.disabled(locked || request == nil)
    }
    private var preferences:some View {
        Card(title:t("本机备份","Local backups"),
             subtitle:t("在这台 Mac 上保留最近两份备份。可恢复语言、启动页、菜单和顶栏指标、曲线范围和入门指引。",
                        "Keep the last two backups on this Mac. Restore language, start page, menu and menu bar metrics, chart range and tips."),
             icon:"clock.arrow.circlepath",tint:.blue) {
            Text(t("外观、快捷操作、应用规则、性能记录、硬件配置和媒体保护不在备份范围内。",
                   "Backups exclude appearance, quick actions, app rules, workload history, hardware settings and media safeguards."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if manager.damaged || manager.current == nil {
                Label(t("无法读取备份或当前设置，已保留原件。","Could not read the backup or current settings. Originals preserved."),
                      systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                Button(t("重新读取","Reload")) { manager.reload() }
            } else if let current = manager.current {
                Divider()
                if let saved = manager.archive.saved {
                    Text(t("所选备份 · ","Selected backup · ") + saved.date.formatted()).font(.headline)
                    let target = saved.settings.resolvingLegacyPanel(current)
                    if target == current { Text(t("当前设置与备份一致。","Settings match this backup.")) }
                    else {
                        Text(t("当前设置 → 备份中的设置","Current → Backup")).font(.caption).foregroundStyle(.secondary)
                        diffs(preferenceNames,current.rows(lang,includeMenuDetails:true),target.rows(lang,includeMenuDetails:true))
                    }
                } else {
                    HStack {
                        Text(t("当前设置","Current settings")).font(.headline)
                        Spacer()
                        Label(t("尚无备份","No backups yet"),systemImage:"clock")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    VStack(spacing:12) {
                        let values = current.rows(lang,includeMenuDetails:true)
                        diffs(preferenceNames,values,values,all:true)
                    }.padding(14).background(XeUI.brand.opacity(0.05),in:RoundedRectangle(cornerRadius:XeUI.innerRadius))
                }
                HStack {
                    trigger(.save).buttonStyle(XePrimary(compact:true))
                    if manager.archive.saved != nil { trigger(.restore) }
                    if manager.archive.undo != nil { trigger(.undo) }
                }
                if manager.archive.older != nil { trigger(.previous) }
                if locked {
                    Text(t("请先结束记录，等待体检、电源操作或 EFI 备份核验完成。","Finish recording and wait for any checkup, power change or EFI backup check to finish."))
                        .foregroundStyle(.secondary)
                }
                if manager.failed {
                    Text(t("未能确认操作，请重新读取并核对设置。","Could not verify the operation. Reload and check your settings."))
                        .foregroundStyle(.orange)
                    Button(t("重新读取","Reload")) { manager.reload() }
                } else if let operation = manager.outcome {
                    Label(operation == .save || operation == .previous ? t("已保存备份。","Backup saved.") :
                        t("已恢复设置。启动页在下次打开应用时生效。","Settings restored. The start page takes effect next launch."),
                        systemImage:"checkmark.circle").foregroundStyle(.green)
                }
            }
        }
    }

    private func preview(_ request:MaintenanceStore.Preview) -> some View {
        VStack(alignment:.leading,spacing:16) {
            Text(title(request.operation)).font(.title2.bold())
            if request.operation == .save || request.operation == .previous {
                let backup = request.operation == .previous ? request.archive.older : nil
                if let backup {
                    Text(backup.date.formatted())
                    Text(t("切换备份只改变恢复时使用的版本。","Switching selects which backup to restore."))
                }
                let values = (backup?.settings.resolvingLegacyPanel(request.before) ?? request.before).rows(lang,includeMenuDetails:true)
                diffs(preferenceNames,values,values,all:true)
            } else {
                diffs(preferenceNames,request.before.rows(lang,includeMenuDetails:true),request.after.rows(lang,includeMenuDetails:true))
                Text(t("先保存当前设置供撤销，再应用并回读以上变更。启动页下次生效。","Save current preferences for undo, then apply and verify. Launch page takes effect next launch."))
            }
            HStack {
                Spacer()
                Button(t("取消","Cancel")) { pending = nil }.keyboardShortcut(.cancelAction)
                Button(t("确认","Confirm")) {
                    _ = manager.perform(request,busy:locked,history:history)
                    pending = nil
                }.disabled(locked).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:480)
    }
    var body:some View {
        XePage {
            preferences
        }
        .sheet(item:$pending,content:preview)
    }
}
