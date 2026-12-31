import SwiftUI

extension SessionSummary {
    var observesApp:Bool { appRequested == true || appUsage != nil }
    var coveredApp:Bool {
        guard let u = appUsage, let seconds = activeSeconds, seconds >= 10, gaps == 0,
              u.missing == 0, (u.helperPartial ?? 0) == 0, u.samples >= 4, u.seconds >= seconds * 0.85, u.seconds <= seconds + 2.5 else { return false }
        return true
    }
}

// These are signs of sustained activity, not proof that faster hardware would help.
enum AppDiagnosis {
    case system, limited, cpu, crowded, io, unclear
    init(_ s:SessionSummary) {
        guard s.observesApp, RunFinding(s) == .observed else { self = .system; return }
        guard s.coveredApp, let u = s.appUsage, let busy = u.busySeconds, let io = u.ioSeconds else {
            self = .limited; return
        }
        if let host = s.meanCPU, let count = s.cpuThreads, count > 0,
           host >= 85, u.averageCPU / Double(count) < host/2 { self = .crowded }
        else if busy >= u.seconds * 0.6 { self = .cpu }
        else if io >= u.seconds * 0.6 { self = .io }
        else { self = .unclear }
    }
    func recommendation(_ s:SessionSummary) -> WorkChange {
        switch self {
        case .cpu where s.workload != .everyday && s.workload != .browser: .concurrency
        case .crowded: .background
        default: RunFinding(s).recommendation
        }
    }
    func message(_ s:SessionSummary,_ l:Lang) -> String {
        let t = l.t
        switch self {
        case .system: return RunFinding(s).message(l)
        case .limited:
            if (s.appUsage?.helperPartial ?? 0) > 0 {
                return t("辅助进程采样不完整。等应用启动完毕后再录一次。若进程频繁启停，可改为仅主进程并重新建立基准。",
                         "Incomplete helper coverage. Record again after startup. If helpers keep restarting, create a new main-process baseline.")
            }
            return t("应用采样不足。保持应用运行，重新连续记录完整任务。","Incomplete app data. Keep the app open and record the full task again.")
        case .crowded:
            return String(format:t("全机 CPU %.0f%%，所选进程约占全机容量 %.0f%%。先核对未计入的其他进程。只暂停无关工作。",
                                   "System CPU %.0f%%, selected processes about %.0f%% of capacity. Check processes outside this selection. Pause only unrelated work."),
                          s.meanCPU ?? 0,(s.appUsage?.averageCPU ?? 0)/Double(max(1,s.cpuThreads ?? 1)))
        case .cpu:
            let lead = t("所选进程持续占用 CPU（100% 相当于一个逻辑线程）。","Sustained CPU activity in selected processes (100% equals one logical thread). ")
            if s.workload == .everyday || s.workload == .browser { return lead + t("用同一操作再测一次，检查是否稳定出现。","Repeat the same steps to check consistency.") }
            return lead + t("若应用允许，先记下并发数，再少开一个任务，比较耗时和能耗。","If supported, note the worker count and try one fewer. Compare time and energy.")
        case .io: return t("所选进程持续读写。固定文件位置和缓存条件再测，读写量本身无法说明磁盘慢。","Sustained I/O. Keep file location and cache state fixed. Volume alone cannot establish storage delay.")
        case .unclear: return t("未发现所选进程的明确瓶颈。请保持观察范围不变，原样复测。","No clear bottleneck in the selected processes. Repeat with the same scope.")
        }
    }
}

struct Trial:Codable,Equatable {
    let id:UUID
    let baseline:Date
    let change:WorkChange
    let before,after:Int?
    init?(_ date:Date,_ change:WorkChange,_ before:Int? = nil,_ after:Int? = nil) {
        guard change != .repeatOnly else { return nil }
        if change == .concurrency {
            guard let before, let after, before != after, (1...256).contains(before), (1...256).contains(after) else { return nil }
        } else if before != nil || after != nil { return nil }
        self.id = UUID()
        self.baseline = date
        self.change = change
        self.before = before
        self.after = after
    }
    var valid:Bool { Trial(baseline,change,before,after) != nil }
    func instruction(_ l:Lang) -> String {
        switch change {
        case .concurrency: l.t("原并发数 \(before ?? 0)，试用值 \(after ?? 0)。复测结束后可在原应用调回 \(before ?? 0)。","Original workers \(before ?? 0), trial \(after ?? 0). After testing, switch back to \(before ?? 0) in the app.")
        case .background: l.t("复测结束后，重新启动本次手动暂停的后台任务。","After testing, resume the background work you paused.")
        case .cooling: l.t("确认温控警告已消失，保留安全通风条件。","Check that thermal alerts have cleared. Keep vents unobstructed.")
        case .power: l.t("复测结束后到「电源与散热」核对原档位，按提示授权恢复。","After testing, open Power & Thermals and authorize restoration of the original preset.")
        case .repeatOnly: ""
        }
    }
}

struct ManualDecision: Codable, Equatable {
    enum Outcome: String, Codable { case kept, restored }
    let change: WorkChange
    let reported: Outcome
    let date: Date
    var trial: Trial?
    func message(_ lang:Lang) -> String {
        let t = lang.t
        let choice = reported == .kept ? t("已选择保留","Kept") : t("自报手动还原","Reported restored")
        return change.name(lang) + " · " + choice + " · " + date.formatted(date:.abbreviated,time:.shortened) +
            t("。只记录你的选择，未核验第三方设置。",". Your report only. External settings are unverified.")
    }
}

struct RestoreReminder:View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    @State private var confirming:Trial?
    @State private var archive = false
    var body:some View {
        let t = lang.t
        if let trial = history.pendingRestore {
            VStack(alignment:.leading,spacing:6) {
                Label(t("待核对的调整","Review a change")+" · "+trial.baseline.formatted(date:.abbreviated,time:.standard),systemImage:"arrow.uturn.backward.circle").font(.headline)
                Text(trial.instruction(lang)).fixedSize(horizontal:false,vertical:true)
                if history.start == nil {
                    Button(t("确认处理结果…","Review outcome…")) { confirming = trial }
                    .confirmationDialog(t("仅清除提醒，不会代改设置","Clear reminder only. No settings will change."),
                        isPresented:Binding(get:{ confirming != nil },set:{ if !$0 { confirming = nil } }),presenting:confirming) { expected in
                        Button(t("已手动恢复","Restored manually")) { history.finishTrial(expected,reported:.restored) }
                        Button(t("决定保留调整","Keep this change")) { history.finishTrial(expected,reported:.kept) }
                    }
                }
            }
        } else if history.restoreError {
            VStack(alignment:.leading,spacing:6) {
                Text(t("恢复提醒无法读取。请先核对并处理上次手动修改的设置。","Unreadable recovery note. Review your previous manual changes first.")).foregroundStyle(.orange)
                HStack {
                    Button(t("重新读取","Reload")) { history.reloadNote() }.disabled(history.start != nil)
                    Button(t("保留原件并重置提醒…","Archive and reset note…")) { archive = true }
                        .disabled(!history.canArchiveNote)
                        .confirmationDialog(t("已手动核对设置？","Have you checked your settings?"),isPresented:$archive) {
                            Button(t("已核对，归档旧提醒","Checked, archive this note")) { history.archiveUnreadableNote() }
                        } message: {
                            Text(t("旧提醒将保留在本机偏好中。不会还原设置或标记恢复成功。","Keep the old note in local preferences. This will not restore settings or mark a successful recovery."))
                        }
                }
            }
        }
    }
}

extension WorkResult {
    func advice(_ s:SessionSummary,_ l:Lang) -> String {
        let t = l.t
        if s.elevated > 0 || (s.thermalAlerts ?? 0) > 0 { return RunFinding(s).message(l) }
        if timePercent > 5 { return t("本次用时增加超过 5%，建议恢复原设置后复核。","Over 5% longer. Restore the original settings and check again.") }
        guard let energyPercent else { return t("能耗覆盖不足，暂时只比较用时。","Incomplete energy data. Compare time only.") }
        if energyPercent > 5 { return t("封装能耗增加超过 5%，请权衡用时并恢复对照复测。","Package energy rose over 5%. Recheck against the original settings.") }
        return t("再按原设置复测一次，排除缓存和后台波动。","Repeat at the original settings to check cache and background variation.")
    }
}
