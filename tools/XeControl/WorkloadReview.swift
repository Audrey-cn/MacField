import SwiftUI

enum WorkChange: String, Codable, CaseIterable {
    case repeatOnly, background, concurrency, cooling, power
    func name(_ l:Lang) -> String {
        switch self {
        case .repeatOnly: l.t("不调整，重复验证","Repeat unchanged")
        case .background: l.t("暂停无关后台任务","Pause unrelated work")
        case .concurrency: l.t("调整任务并发数","Change task concurrency")
        case .cooling: l.t("改善散热条件","Improve cooling")
        case .power: l.t("手动切换电源档位","Change power preset manually")
        }
    }
}

struct WorkContext: Codable {
    var units: Int?
    var baseline: Date?
    var change: WorkChange?
    var matched = false
    var plan:Trial?
    var recovery:UUID?
    var stamp:SeriesStamp?
    var stampLost:Bool?
    var failedSeries:UUID?
    var recordedSeconds:Double?
    static func valid(_ n:Int) -> Bool { (1...1_000_000_000).contains(n) }
}

extension SessionSummary {
    // Only new browser recordings have independent start/stop timestamps.
    // A missing interval at either edge must not turn into a time saving.
    var comparisonSeconds:Double? {
        guard let duration=context?.recordedSeconds else { return activeSeconds }
        guard workload == .browser, let sampled=activeSeconds, duration.isFinite,
              duration >= 10, duration >= sampled-0.05, duration < sampled+2.5 else {return nil}
        return duration
    }
}

extension Workload {
    func unit(_ l:Lang) -> String {
        switch self {
        case .inference: l.t("生成 token 数","Tokens generated")
        case .editing: l.t("导出帧数","Frames exported")
        case .browser: l.t("完成操作轮数","Action sequences")
        case .images: l.t("成功输出张数","Images exported")
        case .compiling: l.t("编译目标数","Build targets")
        case .everyday: l.t("完成操作次数","Actions completed")
        }
    }
    func instruction(_ l:Lang) -> String {
        switch self {
        case .inference: l.t("固定模型、提示和生成设置。记录同一段推理，完成后填写生成的 token 数。","Keep the model, prompt and settings fixed. Enter generated tokens after the run.")
        case .browser: l.t("浏览器或 Electron 应用可选择「含辅助进程」。固定页面、缓存和操作顺序，核对每轮最终画面与响应。","For browsers or Electron, consider including helpers. Keep pages, cache and actions fixed. Check the final frame and response each time.")
        case .images: l.t("使用同一批原图和相同效果、尺寸与格式。先核对输出像素，再填写成功导出的图片数。","Keep the same images, effects, dimensions and format. Verify output pixels and enter the count of successful exports.")
        case .editing: l.t("选择固定时间线和导出设置。记录同一段导出，完成后填写帧数。","Use the same timeline and export settings. Enter the frame count after export.")
        case .compiling: l.t("固定源码、目标和缓存条件。每轮都用相同的构建方式。","Keep the source, targets, cache state and build command the same.")
        case .everyday: l.t("选择可重复的操作序列，用相同文件和步骤完成相同次数。","Repeat the same steps on the same files the same number of times.")
        }
    }
}

enum RunFinding {
    case thermal, critical, pressure, interrupted, brief, limited, observed
    init(_ s:SessionSummary) {
        if (s.criticalCount ?? 0) > 0 { self = .critical }
        else if (s.thermalAlerts ?? 0) > 0 { self = .thermal }
        else if s.elevated > 0 { self = .pressure }
        else if (s.gaps ?? 0) > 0 { self = .interrupted }
        else if (s.activeSeconds ?? 0) < 10 { self = .brief }
        else if s.knownPressure < s.points || s.thermalSamples != s.points { self = .limited }
        else { self = .observed }
    }
    var recommendation: WorkChange {
        switch self {
        case .thermal: .cooling
        case .critical, .pressure: .background
        default: .repeatOnly
        }
    }
    func message(_ l:Lang) -> String {
        switch self {
        case .thermal: l.t("系统曾发出温控警告。先等温度恢复，检查通风，再重复相同工作。","Thermal warning recorded. Allow the Mac to cool, check airflow and repeat.")
        case .critical: l.t("内存压力曾达到严重级别。先保存工作，暂停其他重负载。","Critical memory pressure recorded. Save your work and pause other heavy tasks.")
        case .pressure: l.t("内存压力升高。先暂停无关任务再复测，暂时保留自动显存预算。","Memory pressure rose. Pause unrelated work and repeat with the automatic GPU budget.")
        case .interrupted: l.t("采样有间断。保持唤醒并连续记录，避免把缺失区间算成提速。","Recording interrupted. Keep the Mac awake and record continuously.")
        case .brief: l.t("连续记录至少 10 秒再对比。短任务可连续重复多次。","Record at least 10 continuous seconds. Repeat short tasks in a batch.")
        case .limited: l.t("温控或内存压力读数不完整。请先核对设备状态。","Thermal or memory data is incomplete. Check device status.")
        case .observed: l.t("这段记录未见内存压力或温控警告。先按原设置重复一次，了解正常波动。","No memory or thermal alerts in this run. Repeat unchanged to gauge normal variation.")
        }
    }
}

enum ReviewGate: Equatable {
    case baseline, expired, amount, confirm, interrupted, timing, brief, app, scope, relay, identity, link, ready
    static func check(_ run:SessionSummary, _ old:SessionSummary?) -> Self {
        guard let id = run.context?.baseline else { return .baseline }
        guard let old, old.id == id, run.id > id, run.workload == old.workload else { return .expired }
        guard let n = run.context?.units, WorkContext.valid(n), n == old.context?.units else { return .amount }
        guard run.context?.matched == true, run.context?.change != nil else { return .confirm }
        guard run.gaps == 0, old.gaps == 0 else { return .interrupted }
        guard let a = run.activeSeconds, let b = old.activeSeconds, a.isFinite, b.isFinite, a >= 10, b >= 10 else { return .brief }
        guard (run.context?.recordedSeconds == nil) == (old.context?.recordedSeconds == nil),
              run.comparisonSeconds != nil, old.comparisonSeconds != nil else { return .timing }
        guard run.context?.stampLost != true,old.context?.stampLost != true,
              run.context?.stamp == old.context?.stamp,run.context?.stamp?.valid != false else {return .identity}
        if run.appUsage?.pair != nil || old.appUsage?.pair != nil {
            guard run.context?.stamp?.paired == true,
                  run.appUsage?.pair?.steady == true,old.appUsage?.pair?.steady == true else {return .link}
        } else if run.context?.stamp?.paired == true {return .link}
        if run.observesApp || old.observesApp {
            guard run.coveredApp, old.coveredApp else { return .app }
            guard run.appUsage?.scope == old.appUsage?.scope else { return .scope }
            if run.appUsage?.scope == .withRelays {
                guard let a=run.appUsage,let b=old.appUsage,
                      DirectSummary.comparable(a.direct,b.direct),
                      DirectSummary.comparable(a.indirect,b.indirect) else {return .relay}
            }
        }
        return .ready
    }
    func message(_ l:Lang) -> String {
        switch self {
        case .baseline: l.t("保存任务量后，用这条记录开始复测。","Save the amount of work to use this run as a baseline.")
        case .expired: l.t("原记录已不可用，请重新建立对照。","Reference unavailable. Create a new baseline.")
        case .amount: l.t("请填写实际完成量。任务量不同时仅保留读数。","Enter actual work completed. Different amounts cannot be scored.")
        case .confirm: l.t("确认输入和输出质量可比后才计算变化。","Confirm equivalent input and output quality to evaluate changes.")
        case .interrupted: l.t("记录有间断，无法评估变化。","Gaps prevent evaluation.")
        case .timing: l.t("计时方式不同或采样未覆盖录制时段，请重新建立基准。","Timing methods differ or sample coverage is insufficient. Start a new baseline.")
        case .brief: l.t("两次连续采样都需至少 10 秒。","Both recordings need 10 continuous seconds.")
        case .identity: l.t("程序校验值变化或缺失。确认程序版本后重建基准。","App check missing or changed. Check versions and start a new series.")
        case .link: l.t("两端程序或连接未持续核实。请启用程序校验，等双方连接稳定再建立基准。","Check both apps and their connection. Enable app checks and start once connected.")
        case .relay: l.t("外部启动关系有缺测或数量变化。等待接收程序就绪，再用原应用和相同步骤记录。","External launches changed or were incomplete. Let the recipients settle, then repeat with the same apps and steps.")
        case .scope: l.t("两次记录的应用观察范围不同，无法比较。","The two runs cover different process groups.")
        case .app: l.t("两次都需要同一应用的完整采样，请重新记录。","Record the same app with complete coverage in both runs.")
        case .ready: l.t("同量工作对比。单次结果可能受后台活动影响。","Equal work. Background activity may affect this comparison.")
        }
    }
}

// No speedup claim for an unpaired session, an edited baseline or partial energy coverage.
struct WorkResult {
    let timePercent: Double
    let joulesPerUnit: Double?
    let energyPercent: Double?
    init?(_ run:SessionSummary, _ old:SessionSummary?) {
        guard ReviewGate.check(run,old) == .ready, let old, let seconds = run.comparisonSeconds,
              let reference = old.comparisonSeconds, let n = run.context?.units else { return nil }
        timePercent = (seconds/reference-1)*100
        if run.completeEnergy, old.completeEnergy, let a = run.packageWh, let b = old.packageWh,
           a.isFinite,b.isFinite,a>0,b>0,(a*3600).isFinite,(100*a/b).isFinite {
            energyPercent = (a/b-1)*100
            joulesPerUnit = a*3600/Double(n)
        } else { energyPercent = nil; joulesPerUnit = nil }
    }
}

// Missing service context does not change a process's own counters. It
// prevents a recommendation even when every measured time looks faster.
enum ReviewIssue:Equatable {
    case identity,services,power,unchangedPower,legacyPower,window,legacyWindow

    static func windowIssue(_ runs:[SessionSummary])->Self? {
        guard runs.contains(where:{$0.workload == .browser || $0.appUsage?.windowSamples != nil}) else {return nil}
        var previous:AppWindowKind?
        for run in runs {
            guard let u=run.appUsage,let windows=u.windowSamples else {return .legacyWindow}
            guard u.missing==0,let state=windows.steady(u.samples),
                  previous==nil || state==previous else {return .window}
            previous=state
        }
        return nil
    }

    static func powerIssue(_ runs:[SessionSummary])->Self? {
        guard let first=runs.min(by:{$0.id<$1.id}) else {return nil}
        // Preserve older comparisons, but never silently mix them with
        // observations from a version that reads the power policy.
        if runs.allSatisfy({$0.powerPolicy==nil}) {return nil}
        guard let original=first.powerPolicy else {return .legacyPower}
        for run in runs {
            guard let value=run.powerPolicy else {return .legacyPower}
            guard !value.changed,value.limitW.map({$0>0}) ?? true,
                  (value.limitW==nil)==(original.limitW==nil) else {return .power}
            if run.id != first.id && run.context?.change == .power {
                guard value != original else {return .unchangedPower}
            } else if value != original {return .power}
        }
        return nil
    }

    static func failedSeries(_ row:SessionSummary,in records:[SessionSummary])->UUID? {
        guard let c=row.context,c.stampLost==true else {return nil}
        if let id=c.failedSeries ?? c.stamp?.series { return id }
        // Build 49 retained the explicit reference but no group on failure.
        guard let date=c.baseline ?? c.plan?.baseline else {return nil}
        return records.first(where:{$0.id==date})?.context?.stamp?.series
    }

    static func issue(_ runs:[SessionSummary],in records:[SessionSummary])->Self? {
        guard let latest=runs.max(by:{$0.id<$1.id}) else {return .identity}
        if let id=latest.context?.stamp?.series,records.contains(where:{
            $0.id<=latest.id && failedSeries($0,in:records)==id
        }) {return .identity}
        let reference=latest.appUsage
        for row in runs {
            guard row.context?.stampLost != true else {return .identity}
            guard let app=row.appUsage,app.scope.services else {continue}
            guard app.serviceGaps==0,let count=app.servicePeak,let web=app.webServicePeak,
                  (0...64).contains(count),(0...count).contains(web),
                  count==reference?.servicePeak,web==reference?.webServicePeak else {return .services}
            if count>0 {
                guard let coverage=app.serviceSeconds,abs(coverage-app.seconds)<0.00001,
                      let cpu=app.serviceCPU,cpu.isFinite,cpu>=0 else {return .services}
            } else if app.serviceSeconds != nil || app.serviceCPU != nil {return .services}
        }
        return windowIssue(runs) ?? powerIssue(runs)
    }

    func message(_ l:Lang)->String {
        switch self {
        case .identity: l.t("这组有程序校验失败的记录。保留读数，请从新基准开始。","An app check failed in this series. Readings retained. Start a new baseline.")
        case .window: l.t("浏览器窗口状态变化或缺测。后台页面可能减速。请保持同一标签页和窗口状态，再做复测。","Browser window state changed or was unavailable. Background pages may run slower. Repeat with the same tab and window state.")
        case .legacyWindow: l.t("缺少浏览器窗口记录。请选择浏览器应用，用同一页面重新建立基准。","Window observations are missing. Select the browser app and start a new baseline on the same page.")
        case .services: l.t("同组服务有缺测或数量变化。仅列出读数，等服务稳定后重新记录。","Service coverage is incomplete or counts changed. Readings only. Repeat once services settle.")
        case .power: l.t("功率上限或低电量模式有变化，或读数中断。请核对原设置，再以相同条件建立基准。","Power limit or Low Power Mode changed, or readings were interrupted. Verify the original settings and start a new baseline.")
        case .unchangedPower: l.t("未观察到电源档位变化。请确认设置已生效，暂不判断收益。","No power change was observed. Check that it took effect before judging any benefit.")
        case .legacyPower: l.t("旧记录缺少电源条件。保留原读数，请重新建立基准。","Earlier records lack power conditions. Keep the readings and start a new baseline.")
        }
    }
}

// The first and last runs use the original setting. Account for the
// one-second sampling cadence before interpreting any percentage.
enum TrialFinding: Equatable {
    case checkHealth, competing, variable, similar, shorter, longer, evidence(ReviewIssue)
    static func compare(_ original:Double,_ adjusted:Double,_ followUp:Double) -> Self {
        guard [original,adjusted,followUp].allSatisfy({ $0.isFinite && $0 >= 10 }) else { return .variable }
        func differs(_ a:Double,_ b:Double) -> Bool {
            abs(b-a) > max(1.0, a*0.05)
        }
        guard !differs(original,followUp) else { return .variable }
        guard differs(original,adjusted), differs(followUp,adjusted) else { return .similar }
        return adjusted < min(original,followUp) ? .shorter : .longer
    }
    func message(_ lang:Lang) -> String {
        let t = lang.t
        switch self {
        case .evidence(let issue): return issue.message(lang)
        case .checkHealth: return t("有温控、内存压力提示或读数不完整。先核对系统状态，再做对照。","Thermal or memory alerts, or incomplete readings. Check system health before repeating.")
        case .competing: return t("有一轮全机 CPU 繁忙，所选应用只占一部分。先核对其他任务，再做对照。","Other processes used much of the CPU during at least one run. Recheck background work and repeat.")
        case .variable: return t("两次原设置用时相差较大。先检查缓存和后台负载，暂时无法把差异归于调整。","The two original runs differ. Check cache and background activity before attributing the change.")
        case .similar: return t("调整后的用时与至少一次原设置接近。建议保留原设置。","Trial time is close to at least one original run. Keep the original settings.")
        case .shorter: return t("调整后比两次原设置都短。再用同一任务验证一次，并核对输出质量和能耗。","The trial was shorter than both original runs. Repeat it and check quality and energy.")
        case .longer: return t("调整后比两次原设置都长。建议保留原设置。","The trial took longer than both original runs. Keep the original settings.")
        }
    }
}

// Compare all three originals and both trials, never the fastest trial
// alone. This is an observation rule, not a statistical confidence interval.
struct FiveReadings {
    enum Direction { case lower,higher,overlap,variable }
    let original,trial:[Double]
    let direction:Direction
    let meanChange:Double
    let closestGap:Double?
    let originalSpread,trialSpread:Double
    init?(_ values:[Double],fraction:Double=0.05,minimum:Double=0) {
        guard values.count==5,values.allSatisfy({ $0>0 && $0.isFinite }),
              minimum.isFinite,minimum>=0,fraction.isFinite,(0...1).contains(fraction) else {return nil}
        let a=[values[0],values[2],values[4]].sorted(), b=[values[1],values[3]].sorted()
        original=a;trial=b
        let x=a[0],y=a[2],u=b[0],v=b[1]
        originalSpread=100*((y-x)/y);trialSpread=100*((v-u)/v)
        meanChange=100*((u/2+v/2)/(x/3+a[1]/3+y/3)-1)
        guard meanChange.isFinite,(100*(u/y)).isFinite else{return nil}
        func apart(_ lo:Double,_ hi:Double)->Bool { hi-lo>max(minimum,hi*fraction) }
        // Instability within a group is independent of the minimum gap
        // needed to distinguish two settings. A one-sample difference can
        // exceed 5% on short runs. Do not label those runs repeatable.
        if originalSpread>5 || trialSpread>5 { direction = .variable;closestGap=nil }
        else if apart(v,x) { direction = .lower;closestGap=100*(v/x-1) }
        else if apart(y,u) { direction = .higher;closestGap=100*(u/y-1) }
        else { direction = .overlap;closestGap=nil }
    }
}

// Only chain trials that explicitly reuse the previous restoration as the
// next baseline. Workload labels and similar timings alone never join runs.
struct RepeatedReview {
    enum Outcome { case uncertain, variable, faster, slower, similar }
    let outcome:Outcome
    let issue:ReviewIssue?
    let ordered:[Double]
    let recorded:Bool
    let times:FiveReadings
    let energy:FiveReadings?
    let joulesPerUnit:[Double?]
    let energyTolerance:Double
    var energyChange:Double? {
        guard outcome != .uncertain,let energy,energy.closestGap != nil else {return nil}
        return energy.meanChange
    }
    var timeChange:Double { times.meanChange }
    var supportedChange:Double? { (outcome == .faster || outcome == .slower) ? timeChange : nil }
    init?(_ records:[SessionSummary],baseline:SessionSummary,trial:Trial,
          adjustment:SessionSummary?,restored:SessionSummary?) {
        guard trial.change == .concurrency, trial.valid,
              baseline.context?.change == .repeatOnly,baseline.context?.plan == nil,
              let previousID=baseline.context?.recovery,previousID != trial.id,
              let first=records.first(where: { $0.id==baseline.context?.baseline }),
              let firstTrial=records.first(where: { $0.context?.plan?.id==previousID }),
              let plan=firstTrial.context?.plan,plan.valid,plan.baseline==first.id,
              plan.change == .concurrency,firstTrial.context?.change == .concurrency,
              firstTrial.context?.recovery==nil,plan.before==trial.before,plan.after==trial.after,
              let adjustment, let restored, adjustment.context?.recovery==nil,
              adjustment.context?.plan==trial,trial.baseline==baseline.id,
              restored.context?.recovery==trial.id, restored.context?.change == .repeatOnly,
              restored.context?.plan==nil,adjustment.context?.change == .concurrency,
              firstTrial.id<baseline.id,adjustment.id<restored.id,
              ReviewGate.check(firstTrial,first) == .ready,ReviewGate.check(baseline,first) == .ready,
              ReviewGate.check(adjustment,baseline) == .ready,ReviewGate.check(restored,baseline) == .ready
              else { return nil }
        let all=[first,firstTrial,baseline,adjustment,restored]
        recorded=first.context?.recordedSeconds != nil
        ordered=all.compactMap { $0.comparisonSeconds }
        guard let times=FiveReadings(ordered,minimum:1),let units=first.context?.units,units>0 else{return nil}
        self.times=times
        // A one-second boundary is a larger fraction of a short sample.
        // Use it as a conservative screen, not a sensor error estimate.
        energyTolerance=max(0.05,1/(all.compactMap{$0.activeSeconds}.min() ?? 10))
        joulesPerUnit=all.map { run -> Double? in
            guard run.completeEnergy,let wh=run.packageWh,wh>0,wh.isFinite else{return nil}
            let unit=wh*3600/Double(units)
            return unit.isFinite && unit>0 ? unit:nil
        }
        energy=FiveReadings(joulesPerUnit.compactMap{$0},fraction:energyTolerance)
        issue=ReviewIssue.issue(all,in:records)
        guard issue==nil else {outcome = .uncertain;return}
        let links=all.compactMap { $0.appUsage?.direct }
        guard all.allSatisfy({ RunFinding($0) == .observed && AppDiagnosis($0) != .crowded }),
              links.isEmpty || (links.count==5 && links.allSatisfy({
                  DirectSummary.comparable($0,links.first)
              })) else { outcome = .uncertain;return }
        switch times.direction {
        case .lower: outcome = .faster
        case .higher: outcome = .slower
        case .overlap: outcome = .similar
        case .variable: outcome = .variable
        }
    }
    func energyMessage(_ l:Lang) -> String {
        let t=l.t
        guard outcome != .uncertain else {return t("环境不一致，仅列出封装读数。","Conditions differ. Package readings only.")}
        guard let energy else {return t("封装能耗覆盖不足，无法判断是否节能。","Package energy incomplete. No savings estimate.")}
        switch energy.direction {
        case .variable: return t("同一设置的封装能耗波动较大，暂不判断节能。","Package energy varied at the same setting. Repeat before judging savings.")
        case .overlap: return t("封装能耗没有稳定差异。","No clear difference in package energy.")
        case .higher,.lower:
            return String(format:t("每单位封装能耗平均变化 %+.1f%%，最接近的两轮相差 %+.1f%%。",
                                   "Package energy per unit changed %+.1f%% on average. Closest pair %+.1f%%. "),
                          energy.meanChange,energy.closestGap ?? 0)
        }
    }
    func message(_ l:Lang) -> String {
        let t=l.t
        let headline:String
        switch outcome {
        case .uncertain:
            if let issue {return issue.message(l)}
            return t("系统状态或包外进程关系不一致。先复核环境，暂不判断收益。","Check system health and external launches before judging a benefit.")
        case .variable: headline=t("同一设置的用时波动较大。检查预热与后台任务，先保留原设置。","Times varied at the same setting. Check warm-up and background work. Keep the original settings. ")
        case .similar: headline=t("两次试用未稳定拉开差距，暂不判断提速。","No consistent timing difference. ")
        case .slower: headline=t("两次试用都比三次原设置慢。请在原应用核对是否已恢复。","Both trials were slower than all three originals. Verify restoration. ")
        case .faster:
            headline=String(format:t("两次试用都较短。平均用时减少 %.1f%%，最慢试用仍比最快原设置短 %.1f%%。",
                                      "Both trials were shorter. Mean time fell %.1f%%. The slowest trial beat the fastest original by %.1f%%. "),
                            -timeChange,-(times.closestGap ?? 0))
        }
        var result=headline+energyMessage(l)
        if outcome == .faster {
            if l == .en { result=result.trimmingCharacters(in:.whitespaces)+" " }
            if energy?.direction == .higher {
                result+=t("省时但封装能耗升高，按任务优先级取舍。","Faster, with higher package energy. Choose by priority.")
            } else if energy?.direction == .lower {
                result+=t("核对输出质量后，仅为同一任务考虑试用值。","Check output quality before reusing this setting for the same work.")
            } else {
                result+=t("核对质量后再决定是否为同类任务采用。","Verify quality before applying to similar work.")
            }
        }
        return result
    }
}

// Tie all three records to a single trial. A manual choice never certifies
// that a third-party preference actually changed.
struct RestorationReview {
    let baseline: SessionSummary
    let trial: Trial
    let adjustment: SessionSummary?
    let restored: SessionSummary?
    let repeated:RepeatedReview?
    let issue:ReviewIssue?
    // Reopening the original baseline after the follow-up must not make
    // that same restoration eligible for another "third run".
    var pendingRecoveryID:UUID? { restored == nil ? trial.id : nil }
    init?(_ decision: ManualDecision?, _ records: [SessionSummary]) {
        guard let decision, decision.reported == .restored, let trial = decision.trial, trial.valid,
              trial.change == decision.change,
              let ref = records.first(where:{ $0.id == trial.baseline }) else { return nil }
        self.baseline = ref
        self.trial = trial
        adjustment = records.first { $0.context?.baseline == ref.id && $0.context?.plan == trial &&
                                     $0.context?.change == trial.change && $0.id > ref.id }
        restored = records.first { $0.context?.baseline == ref.id && $0.context?.recovery == trial.id &&
                                   $0.context?.change == .repeatOnly && $0.context?.plan == nil && $0.id > ref.id }
        repeated=RepeatedReview(records,baseline:ref,trial:trial,adjustment:adjustment,restored:restored)
        issue=ReviewIssue.issue([ref,adjustment,restored].compactMap{$0},in:records)
    }
    var paired: Bool {
        guard let adjustment, let restored, restored.id > adjustment.id else { return false }
        return WorkResult(adjustment,baseline) != nil && WorkResult(restored,baseline) != nil
    }
    var finding:TrialFinding? {
        guard paired, let adjustment, let restored, let first=baseline.comparisonSeconds,
              let middle=adjustment.comparisonSeconds, let last=restored.comparisonSeconds else { return nil }
        if let issue {return .evidence(issue)}
        guard [baseline,adjustment,restored].allSatisfy({ RunFinding($0) == .observed }) else { return .checkHealth }
        if [baseline,adjustment,restored].contains(where:{ AppDiagnosis($0) == .crowded }) { return .competing }
        return TrialFinding.compare(first,middle,last)
    }
    func message(_ lang:Lang) -> String {
        let t = lang.t
        guard let restored else {
            return t("已记录手动恢复。回到原设置，用同一份输入再做一轮，核对是否回到基准。","Restoration reported. Repeat the original task at its initial settings to compare with the baseline.")
        }
        guard let result = WorkResult(restored,baseline) else {
            return ReviewGate.check(restored,baseline).message(lang)
        }
        if let issue {return issue.message(lang)}
        if let repeated {
            return t("两次调整和恢复，共五轮。","Two trials with restoration, five runs. ")+repeated.message(lang)
        }
        let recorded=baseline.context?.recordedSeconds != nil
        let delta = String(format:recorded ? t("恢复后录制用时相对基准 %+.1f%%。","Recorded time after restoration vs. baseline %+.1f%%. ") : t("恢复后采样时长相对基准 %+.1f%%。","Sample time after restoration vs. baseline %+.1f%%. "),result.timePercent)
        guard paired, let adjustment, let changed = WorkResult(adjustment,baseline) else {
            return delta+t("缺少同量的调整记录，只能核对恢复前后的两次读数。","No comparable trial. Only the baseline and follow-up can be compared.")
        }
        return String(format:recorded ? t("相对基准，试用录制用时 %+.1f%%，恢复后 %+.1f%%。","Recorded time vs. baseline – trial %+.1f%%, after restoration %+.1f%%. ") : t("相对基准，调整后采样时长 %+.1f%%，恢复后 %+.1f%%。","Sample time vs. baseline – trial %+.1f%%, after restoration %+.1f%%. "),changed.timePercent,result.timePercent)
            + (finding?.message(lang) ?? "")
    }
}

struct RepeatedDetails:View {
    let lang:Lang
    let review:RepeatedReview
    @State var expanded=false
    var body:some View {
        let t=lang.t
        DisclosureGroup(t("逐轮用时与封装能耗","Timing and package energy by run"),isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:7) {
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:5) {
                    GridRow {
                        Text(t("轮次","Run"));Text(review.recorded ? t("录制秒数","Recorded s") : t("采样秒数","Sampled s"));Text(t("封装 J / 单位","Package J / unit"))
                    }.foregroundStyle(.secondary)
                    ForEach(0..<5,id:\.self) { i in
                        GridRow {
                            Text(i%2==0 ? t("原设置 ","Original ")+String(i/2+1) : t("试用 ","Trial ")+String(i/2+1))
                            Text(String(format:"%.2f",review.ordered[i]))
                            Text(review.joulesPerUnit[i].map{String(format:"%.4g",$0)} ?? "—")
                        }.foregroundStyle(i%2==0 ? Color.primary : Color.accentColor)
                    }
                }.monospacedDigit()
                Text(String(format:t("用时波动 · 原设置 %.1f%%，试用 %.1f%%。","Time spread · original %.1f%%, trial %.1f%%. "),
                            review.times.originalSpread,review.times.trialSpread))
                if let energy=review.energy {
                    Text(String(format:t("能耗波动 · 原设置 %.1f%%，试用 %.1f%%。两组差异须超过 %.1f%%。",
                                         "Energy spread · original %.1f%%, trial %.1f%%. Threshold %.1f%%."),
                                energy.originalSpread,energy.trialSpread,review.energyTolerance*100))
                }
                Text(t("波动按极差占最大值计算。请保持相同缓存状态和后台任务，缺测显示为横线。","Spread is range divided by maximum. Keep cache state and background tasks consistent. A dash means missing."))
                    .foregroundStyle(.secondary)
            }.font(.callout).padding(.top,4).fixedSize(horizontal:false,vertical:true)
        }
        Text(t("封装能耗包括同期其他任务，无法单独归给所选应用。","Package energy includes concurrent work. App-only energy is unknown."))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
}

// For a fixed series, (max - min) / max cannot decrease when we add
// readings. Once either setting exceeds the limit, another day cannot fix it.
struct RetestDrift {
    let original,trial:Double
    let originalEnergy,trialEnergy:Double?
    let workers:Int
    var timingUnstable:Bool { original>0.05 || trial>0.05 }
    var energyUnstable:Bool { (originalEnergy ?? 0)>0.05 || (trialEnergy ?? 0)>0.05 }
    // An incomplete energy record cannot be repaired by adding another run.
    // Keep a usable timing or energy comparison available independently.
    var readingsOnly:Bool { timingUnstable && (originalEnergy == nil || energyUnstable) }
    init?(_ seconds:[Double],workers:Int,packageWh:[Double]=[]) {
        guard seconds.count >= 3, seconds.count % 2 == 1,
              seconds.allSatisfy({ $0.isFinite && $0 >= 10 }), (1...256).contains(workers) else {return nil}
        func spread(_ values:[Double],_ index:Int)->Double {
            let values=stride(from:index,to:values.count,by:2).map {values[$0]}
            guard let low=values.min(),let high=values.max() else {return 0}
            return (high-low)/high
        }
        original=spread(seconds,0)
        trial=spread(seconds,1)
        if packageWh.count==seconds.count,packageWh.allSatisfy({$0.isFinite && $0>0}) {
            originalEnergy=spread(packageWh,0)
            trialEnergy=spread(packageWh,1)
        } else {
            originalEnergy=nil
            trialEnergy=nil
        }
        self.workers=workers
        guard timingUnstable || energyUnstable else {return nil}
    }
    func reason(_ lang:Lang)->String {
        let t=lang.t
        func part(_ name:String,_ value:Double)->String {
            let percent=value<0.0505 ? t("超过 5%","over 5%") : String(format:"%.1f%%",value*100)
            return name+percent
        }
        var parts=[String]()
        if original>0.05 {parts.append(part(t("原设置用时波动","Original spread in time "),original))}
        if trial>0.05 {parts.append(part(t("试用设置用时波动","Trial spread in time "),trial))}
        if let originalEnergy,originalEnergy>0.05 {parts.append(part(t("原设置封装能耗波动","Original package energy spread "),originalEnergy))}
        if let trialEnergy,trialEnergy>0.05 {parts.append(part(t("试用设置封装能耗波动","Trial package energy spread "),trialEnergy))}
        var note=parts.joined(separator:t("，",", "))+t("。追加记录也无法将上述波动降至 5% 以内。",". More runs cannot bring these spreads within 5%. ")
        if originalEnergy == nil {note+=t("封装能耗覆盖不足。","Package energy coverage is incomplete. ")}
        if readingsOnly {
            return note+t("本组无法判断提速或节能。请重新建立基准。","Speed and energy benefits remain unknown. Start a fresh baseline.")
        }
        return note+(timingUnstable
            ? t("判断提速需新建基准。封装能耗可单独复核。","Start a fresh baseline for timing. Package energy can still be reviewed separately.")
            : t("判断节能需新建基准。用时可单独复核。","Start a fresh baseline for energy. Timing can still be reviewed separately."))
    }
    func instructions(_ kind:Workload,_ lang:Lang)->String {
        let t=lang.t
        let first=t("先将并发数恢复到 \(workers)，等后台任务结束。","Restore \(workers) workers and let background activity settle. ")
        if kind == .compiling {
            return first+t("每轮都用同一种构建方式和缓存状态。若要预热，请在计时前完成。请核对新构建的进程号。","Match the build type and cache state each time. Finish any warm-up before recording. Check the new build PID.")
        }
        return first+kind.instruction(lang)
    }

    static func current(_ run:SessionSummary,in records:[SessionSummary],decision:ManualDecision?) -> Self? {
        guard run.context?.recovery != nil else {return nil}
        if run.context?.stamp != nil {
            return SavedSeries.list(records).first(where:{$0.latest.id==run.id})?.result.drift
        }
        guard let result=RestorationReview(decision,records),result.restored?.id==run.id,
              result.trial.change == .concurrency, let workers=result.trial.before else {return nil}
        if let repeated=result.repeated {
            guard repeated.outcome == .variable else {return nil}
            // Units are identical across all five runs, so the relative
            // spread in energy per unit is the package energy spread.
            return Self(repeated.ordered,workers:workers,packageWh:repeated.joulesPerUnit.compactMap{$0})
        }
        guard result.finding == .variable, let middle=result.adjustment else {return nil}
        let rows=[result.baseline,middle,run]
        return Self(rows.compactMap{$0.comparisonSeconds},workers:workers,
                    packageWh:rows.compactMap{$0.completeEnergy ? $0.packageWh : nil})
    }

    // Opening an earlier baseline must not bypass a later, decisive spread.
    // Previously saved recovery notes always retain their normal controls.
    static func readingsOnly(_ run:SessionSummary,in records:[SessionSummary],decision:ManualDecision?) -> Self? {
        let result:Self?
        if let id=run.context?.stamp?.series {
            result=SavedSeries.list(records).first(where:{$0.id==id})?.result.drift
        } else if let review=RestorationReview(decision,records),let last=review.restored,
                  review.baseline.id==run.id || review.adjustment?.id==run.id {
            result=current(last,in:records,decision:decision)
        } else {
            result=current(run,in:records,decision:decision)
        }
        return result?.readingsOnly == true ? result:nil
    }
}

// Walk explicit baseline → trial → recovery links backwards. A recovered
// baseline is also the next original; it must not count twice. Refuse to
// skip a bad or aged-out link while presenting the rest as a complete series.
struct SeriesReview {
    enum State { case incomplete, waiting, conditions, variable, similar, shorter, longer }
    var state=State.incomplete
    var issue:ReviewIssue?
    var trials=0
    var elapsed=0.0
    var start:Date?
    var last:Date?
    private(set) var concurrency:Trial?
    private(set) var drift:RetestDrift?
    var timeMargin:Double?
    var energyMargin:Double?
    // The trial timestamp may include fractional seconds. Round *up* for
    // display so following the on-screen time can never start too early.
    var nextTrial:Date? {
        guard state == .waiting,let start else {return nil}
        return Date(timeIntervalSinceReferenceDate:ceil(start.timeIntervalSinceReferenceDate+86400))
    }
    init?(_ records:[SessionSummary],latest:SessionSummary) {
        guard let stamp=latest.context?.stamp,stamp.valid,latest.context?.recovery != nil else {return nil}
        let rows=records.filter { $0.context?.stamp?.series==stamp.series }
        guard rows.count<=20,Set(rows.map(\.id)).count==rows.count else {return}
        var end=latest
        var runs=[end]
        var plans=Set<UUID>()
        var settings:Trial?
        var firstTest:Date?,lastTest:Date?
        while let id=end.context?.recovery {
            let trials=rows.filter { $0.context?.plan?.id==id }
            guard plans.insert(id).inserted,trials.count==1,let test=trials.first,
                  let plan=test.context?.plan,plan.valid,plan.change == .concurrency,
                  let base=rows.first(where:{ $0.id==plan.baseline }),
                  test.context?.change == plan.change,test.context?.recovery == nil,
                  end.context?.change == .repeatOnly,end.context?.plan == nil,
                  end.id>test.id,ReviewGate.check(test,base) == .ready,
                  ReviewGate.check(end,base) == .ready else {return}
            if let previous=settings {
                guard previous.before==plan.before,previous.after==plan.after else {return}
            } else {settings=plan}
            if lastTest==nil {lastTest=test.id}
            firstTest=test.id
            runs += [test,base];end=base
        }
        guard end.context?.baseline==nil,end.context?.plan==nil,
              let firstTest,let lastTest,Set(runs.map(\.id)).count==runs.count,
              rows.filter({$0.id<=latest.id}).count==runs.count else {return}
        start=firstTest;last=lastTest
        trials=plans.count
        elapsed=lastTest.timeIntervalSince(firstTest)
        issue=ReviewIssue.issue(runs,in:records)
        guard issue==nil else {state = .conditions;return}
        for row in runs {
            guard row.coveredApp,row.cpuThreads==latest.cpuThreads,
                  RunFinding(row) == .observed,AppDiagnosis(row) != .crowded,
                  let app=row.appUsage,(app.outsidePeak ?? 0)==0 else {state = .conditions;return}
        }
        let seconds=runs.compactMap{$0.comparisonSeconds}
        let wh=runs.compactMap{ $0.completeEnergy ? $0.packageWh : nil }
        concurrency=settings
        if let before=settings?.before,let unstable=RetestDrift(seconds,workers:before,packageWh:wh) {
            drift=unstable
        }
        guard trials>=2,elapsed>=86400 else {state = drift?.timingUnstable == true ? .variable : .waiting;return}
        func ranges(_ values:[Double],minimum:Double,threshold:Double)->(State,Double?) {
            guard values.count==runs.count,values.allSatisfy({$0.isFinite && $0>0}) else {return (.incomplete,nil)}
            let originals=values.indices.filter{$0%2==0}.map{values[$0]}
            let changes=values.indices.filter{$0%2==1}.map{values[$0]}
            guard let a=originals.min(),let b=originals.max(),let x=changes.min(),let y=changes.max() else {return (.incomplete,nil)}
            guard (b-a)/b<=0.05,(y-x)/y<=0.05 else {return (.variable,nil)}
            if a-y>max(minimum,a*threshold) {return (.shorter,100*(y/a-1))}
            if x-b>max(minimum,x*threshold),(100*x/b).isFinite {return (.longer,100*(x/b-1))}
            return (.similar,nil)
        }
        (state,timeMargin)=ranges(seconds,minimum:1,threshold:0.05)
        energyMargin=ranges(wh,minimum:0,threshold:max(0.05,1/(runs.compactMap{$0.activeSeconds}.min() ?? 10))).1
    }
    func text(_ l:Lang)->String {
        let t=l.t
        let intro=t("已串联 \(trials) 次试用、\(trials+1) 次原设置。","Linked \(trials) trials and \(trials+1) originals. ")
        if let drift,drift.timingUnstable {
            let energy=energyMargin.map { String(format:t("封装能耗最近一对 %+.1f%%。"," Closest package energy pair %+.1f%%."),$0) } ?? ""
            return intro+drift.reason(l)+energy
        }
        switch state {
        case .incomplete: return t("有缺失、分支或设置变化。请从新基准开始，旧读数仍可单独查看。","Missing links, branches or setting changes. Start a fresh baseline. Older readings remain available.")
        case .waiting: return intro+(drift?.reason(l) ?? "")+t("请用本组最近的恢复记录继续试用和恢复。两次试用至少相隔 24 小时，提前复测只用于短期对照。"," Continue from this series’ latest restoration. Trials must span at least 24 hours. Earlier runs count only as short-term checks.")
        case .conditions: if let issue {return intro+issue.message(l)};return intro+t("系统状态、服务覆盖或外部启动不够稳定，暂不判断跨日收益。","System health, service coverage or external launches prevent a longer-term conclusion.")
        default: break
        }
        let time=timeMargin.map { String(format:t("最接近的两轮，试用时长 %+.1f%%。","Closest pair, trial time %+.1f%%. "),$0) }
            ?? (state == .variable ? t("组内用时波动超过 5%。","Time spread exceeds 5%. ") : t("用时差距不足。","No clear timing gap. "))
        let energy=energyMargin.map { String(format:t("封装能耗最近一对 %+.1f%%。","Closest package energy pair %+.1f%%."),$0) }
            ?? drift?.reason(l) ?? t("封装能耗差异未确认。","Package energy difference unconfirmed.")
        return intro+time+energy
    }
}

// Decisions are a single recovery reminder. A completed series remains
// available even after a different app has replaced that reminder. Derive
// this index only from explicit links, never a process name or workload.
struct SavedSeries:Identifiable {
    let id:UUID
    let latest:SessionSummary
    let result:SeriesReview
    static func list(_ records:[SessionSummary])->[Self] {
        var seen=Set<UUID>()
        var list=[Self]()
        for row in records.sorted(by:{$0.id > $1.id}) {
            // A new pending trial or identity failure must not expose a stale
            // continuation. A historical result can still be opened manually.
            if let failed=ReviewIssue.failedSeries(row,in:records) {seen.insert(failed)}
            guard let stamp=row.context?.stamp,seen.insert(stamp.series).inserted,
                  let result=SeriesReview(records,latest:row) else {continue}
            list.append(Self(id:stamp.series,latest:row,result:result))
        }
        return list
    }
}

private struct NextTrialTime:View {
    let lang:Lang
    let due:Date
    var body:some View {
        TimelineView(.periodic(from:.now,by:30)) { tick in
            Label(tick.date>=due
                  ? lang.t("已满 24 小时，可重新核对任务后复测","24 hours elapsed. Verify the task before retesting.")
                  : lang.t("最早复测时间 ","Retest from ")+due.formatted(date:.abbreviated,time:.standard),
                  systemImage:"clock")
                .font(.callout).foregroundStyle(.indigo)
        }
    }
}

private struct SavedSeriesList:View {
    let lang:Lang
    @ObservedObject var focus:AppFocus
    let history:TrendHistory
    let entries:[SavedSeries]
    let review:(SessionSummary)->Void
    @State private var expanded=false
    var body:some View {
        let t=lang.t
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:10) {
                Text(t("按每次建立的基准分组。选回原程序后核对任务和输入。历史保留 20 条记录，应用间不合并收益。","Each baseline is separate. Reselect the app and verify inputs. Up to 20 records are retained. Results are never pooled across apps."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                ForEach(entries) { item in
                    let run=item.latest
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(run.workload.name(lang)).bold()
                            Text(run.id.formatted(date:.abbreviated,time:.standard))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(t("查看本组","Review series")) {review(run)}
                    }
                    if let units=run.context?.units {
                        Text(run.workload.unit(lang)+" "+String(units)).font(.callout)
                    }
                    if let due=item.result.nextTrial {
                        if let drift=item.result.drift {Text(drift.reason(lang)).font(.callout)}
                        NextTrialTime(lang:lang,due:due)
                    } else {
                        Text(item.result.text(lang)).font(.callout).fixedSize(horizontal:false,vertical:true)
                    }
                    if let plan=item.result.concurrency,let before=plan.before,let after=plan.after {
                        let binding=history.binding(run)
                        Text(t("并发数 ","Workers ")+"\(before) → \(after) → \(before) · " +
                             (binding == .ready || binding == .confirm
                              ? t("已匹配当前程序","Current app matches")
                              : t("请选回原程序与范围","Reselect the original app and scope")))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top,5)
        } label: {
            Label(t("各应用的复测记录","App retests")+" · \(entries.count)",systemImage:"rectangle.stack")
        }
    }
}
struct SeriesPanel:View {
    let lang:Lang
    let result:SeriesReview
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Label(lang.t("跨日复核","Longer-term review"),systemImage:"calendar.badge.clock").font(.headline)
            if let start=result.start,let last=result.last {
                Text(start.formatted(date:.abbreviated,time:.shortened)+" → "+last.formatted(date:.abbreviated,time:.shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(result.text(lang)).font(.callout).fixedSize(horizontal:false,vertical:true)
            if let due=result.nextTrial {NextTrialTime(lang:lang,due:due)}
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.indigo.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
    }
}

struct RestorationCard:View {
    let lang:Lang
    let result:RestorationReview
    let review:(SessionSummary)->Void
    private func bar(_ label:String,_ seconds:Double,_ peak:Double,_ color:Color) -> some View {
        HStack {
            Text(label).frame(minWidth:106,alignment:.leading)
            ProgressView(value:seconds,total:peak).tint(color).accessibilityHidden(true)
            Text(String(format:"%.1f s",seconds)).monospacedDigit()
        }.accessibilityElement(children:.combine)
    }
    var body:some View {
        let t=lang.t
        VStack(alignment:.leading,spacing:7) {
            Label(t("恢复后复核","After restoration")+" · "+result.baseline.workload.name(lang),
                  systemImage:"checklist").font(.headline)
            if result.repeated==nil,result.paired, let first=result.baseline.comparisonSeconds,
               let middle=result.adjustment?.comparisonSeconds, let last=result.restored?.comparisonSeconds {
                let peak=max(first,middle,last)
                VStack(spacing:4) {
                    bar(t("原设置","Original"),first,peak,.secondary)
                    bar(t("试用设置","Trial"),middle,peak,.accentColor)
                    bar(t("手动恢复后","After restore"),last,peak,.secondary)
                }.font(.callout)
            }
            Text(result.message(lang)).fixedSize(horizontal:false,vertical:true)
            if let repeatResult=result.repeated {
                RepeatedDetails(lang:lang,review:repeatResult)
            }
            if result.paired {
                Text(result.repeated == nil
                     ? t("用时差值须同时超过 1 秒和 5%。请在原应用核对设置。","Time differences must exceed both 1 s and 5%. Verify settings in the app.")
                     : t("同一设置波动须在 5% 以内。两组用时须相差超过 1 秒和 5%。","Spread must stay within 5% per setting. Times must differ by over 1 s and 5% between settings."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Menu(t("查看相关记录","Review sessions")) {
                Button(t("打开原基准","Open baseline")) { review(result.baseline) }
                if let run = result.adjustment {
                    Button(t("调整记录","Trial")) { review(run) }
                }
                if let run = result.restored {
                    Button(result.finding == .variable ? t("检查波动与重测","Review variability") : t("恢复记录","Follow-up")) { review(run) }
                }
            }
            Text(result.baseline.id.formatted(date:.abbreviated,time:.standard))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(Color.accentColor.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
    }
}

struct WorkloadGuide: View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    let review, compare: (SessionSummary)->Void
    @State private var discard = false
    var body:some View {
        let t = lang.t
        let active = history.start != nil
        let kind = history.workload
        let recent = history.records.first { $0.workload == kind }
        Card(title:t("工作负载诊断","Workload review"),subtitle:t("记录全机读数，保存后查看建议并复测。不会自动启动任务或修改设置。",
                "Record system metrics, review findings and repeat. No tasks or settings are changed automatically."),icon:"waveform.path.ecg",tint:.indigo) {
            RestoreReminder(lang:lang,history:history)
            if !active, history.pendingRestore == nil, !history.restoreError,
               let result = RestorationReview(history.decision,history.records) {
                RestorationCard(lang:lang,result:result,review:review)
                if let completed=result.restored,let series=SeriesReview(history.records,latest:completed) {
                    SeriesPanel(lang:lang,result:series)
                }
            }
            HStack {
                Picker(t("工作类型","Workload"),selection:$history.workload) {
                    ForEach(Workload.allCases,id:\.self) { Text($0.name(lang)).tag($0) }
                }.frame(maxWidth: 240).disabled(active)
                Spacer(minLength: 8)
                if !active {
                    if history.paused {
                        Button(t("恢复采样","Resume sampling")) { history.paused = false }
                    } else {
                        Button(t("开始记录","Record")) { history.begin(kind) }
                            .disabled(history.saveError).buttonStyle(.borderedProminent)
                    }
                }
            }
            Text(kind.instruction(lang)).fixedSize(horizontal:false,vertical:true)
            if let start = history.start {
                if history.retest?.recovery != nil {
                    Label(t("恢复后复核","After restoration"),systemImage:"checklist").foregroundStyle(.blue)
                } else if let change = history.retest?.change {
                    Label(t("复测","Retest")+" · "+change.name(lang),systemImage:"repeat").foregroundStyle(.blue)
                }
                HStack {
                    Image(systemName:history.paused ? "pause.circle" : "record.circle.fill").foregroundStyle(.red)
                    Text(start,style:.timer).monospacedDigit()
                    Text(history.paused ? t("已暂停","Paused") : t("采样点 ","Samples ")+String(history.summary?.points ?? 0))
                    if let m = history.summary?.peakMiB {
                        Text(String(format:t("共享峰值 %.0f MiB","Peak %.0f MiB"),m)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(history.paused ? t("继续","Resume") : t("暂停","Pause")) { history.paused.toggle() }
                    Spacer(minLength: 8)
                    Button(t("放弃","Discard")) { discard = true }
                        .confirmationDialog(t("放弃本次记录？","Discard this recording?"),isPresented:$discard) {
                            Button(t("放弃记录","Discard"),role:.destructive) { history.start = nil }
                        }
                    Button(t("保存并诊断","Save & review")) {
                        if history.save(), let latest = history.records.first { review(latest) }
                    }.disabled(history.summary == nil || history.saveError).buttonStyle(.borderedProminent)
                }
                Text(t("关窗后继续记录。可从菜单栏结束并保存。","Recording continues with the window closed. Finish from the menu bar.")).font(.caption).foregroundStyle(.secondary)
                if let item = history.summary, item.elevated > 0 || (item.thermalAlerts ?? 0) > 0 {
                    Text(RunFinding(item).message(lang)).foregroundStyle(.orange)
                }
            } else {
                if let item = recent {
                    Divider()
                    HStack {
                        Text(t("最近记录","Latest session")).fontWeight(.medium)
                        Text(item.id.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary)
                    }
                    Text(AppDiagnosis(item).message(item,lang)).font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button(t("查看诊断与复测","Review & retest")) { review(item) }
                        Button(t("对比读数","Compare readings")) { compare(item) }
                    }
                }
                if history.pendingRestore == nil, !history.restoreError {
                    let entries=SavedSeries.list(history.records)
                    if !entries.isEmpty {
                        SavedSeriesList(lang:lang,focus:history.focus,history:history,entries:entries,review:review)
                    }
                }
            }
        }
    }
}

struct WorkloadReview: View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    let selected:SessionSummary
    let navigate: ((SectionTab)->Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var matched = false
    @State private var change = WorkChange.repeatOnly
    @State private var failed = false
    @State private var copied = false
    @State private var discardEdits = false
    @State private var before = ""
    @State private var after = ""
    @State private var confirmed = false
    @State private var startedFailed = false
    @State private var confirmedOriginal = false
    @State private var confirmBaseline = false
    @State private var appendReading = false
    private var drift:RetestDrift? {
        RetestDrift.current(run,in:history.records,decision:history.decision)
    }
    private var restrictedAppend:RetestDrift? {
        guard history.pendingRestore==nil,recoveryID==nil else {return nil}
        return RetestDrift.readingsOnly(run,in:history.records,decision:history.decision)
    }
    private var plan:Trial? {
        if change == .concurrency {
            return Trial(run.id,change,Int(before),Int(after))
        }
        return Trial(run.id,change)
    }
    private var recoveryID:UUID? {
        guard change == .repeatOnly, let result = RestorationReview(history.decision,history.records),
              result.baseline.id == run.id else { return nil }
        return result.pendingRecoveryID
    }
    private var prepared:Trial? {
        guard let item = history.pendingRestore, item.baseline == run.id, item.change == change,
              item.before == plan?.before, item.after == plan?.after, plan != nil else { return nil }
        return item
    }
    private var canStart:Bool {
        guard !dirty, valid, history.start == nil, !history.paused, !history.saveError,
              restrictedAppend == nil || appendReading,
              !run.observesApp || run.coveredApp else { return false }
        let state = history.binding(run)
        guard state == .ready || (state == .confirm && confirmed) else { return false }
        return !history.restoreError && (prepared != nil || (history.pendingRestore == nil && (change == .repeatOnly || plan != nil)))
    }
    private var followUp:RestorationReview? {
        guard !dirty, history.pendingRestore == nil, !history.restoreError,
              let review = RestorationReview(history.decision,history.records),
              review.adjustment?.id == run.id, review.restored == nil,
              ReviewGate.check(run,review.baseline) == .ready else { return nil }
        return review
    }
    private var reusable:Trial? {
        guard drift?.timingUnstable != true else {return nil}
        if run.context?.stamp != nil {
            return SavedSeries.list(history.records).first(where:{$0.latest.id==run.id})?.result.concurrency
        }
        guard let review=RestorationReview(history.decision,history.records),
              review.paired,review.issue==nil,review.restored?.id==run.id,review.repeated==nil,
              review.trial.change == .concurrency else {return nil}
        return review.trial
    }
    @ViewBuilder private func newBaseline(_ reason:RetestDrift) -> some View {
        let t=lang.t
        let state=history.binding(run)
        let ready=state == .ready || state == .confirm
        let needsCheck=run.context?.stamp != nil && !history.focus.checkSeries
        Card(title:t("重新建立基准","Start a fresh baseline"),icon:"arrow.counterclockwise",tint:.orange) {
            if run.context?.stamp == nil { Text(reason.reason(lang)) }
            Text(reason.instructions(run.workload,lang)).fixedSize(horizontal:false,vertical:true)
            if !ready || needsCheck {
                Text(t("请在性能页选回原应用及观察范围，使用过程序校验时请重新开启。","Reselect the original app and scope in Performance. Re-enable app checks if previously used."))
                    .foregroundStyle(.orange)
            }
            Button(t("录制新基准…","Record fresh baseline…")) {confirmBaseline=true}
                .buttonStyle(.borderedProminent)
                .disabled(!ready || needsCheck || history.paused || history.saveError || history.start != nil)
                .confirmationDialog(t("已核对原设置和任务？","Original settings and task verified?"),
                                    isPresented:$confirmBaseline) {
                    Button(t("已核对，开始记录","Verified, start recording")) {
                        if history.restartBaseline(run,confirmed:true) { dismiss() } else { startedFailed=true }
                    }
                } message: {
                    Text(t("请确认选中了同一应用和任务。新记录将独立保存，不沿用原工作量，不更改任何应用设置。","Confirm the same app and task. This starts an independent recording with a new work amount. No settings will change."))
                }
        }
    }
    @ViewBuilder private func afterRestore(_ review:RestorationReview) -> some View {
        let baseline=review.baseline
        let state=history.binding(baseline)
        let t=lang.t
        Card(title:t("按原设置复核","Repeat at original settings"),icon:"arrow.counterclockwise",tint:.indigo) {
            Text(t("已记录手动恢复。请在原应用核对设置，重复相同任务。","Restoration reported. Verify the settings in the app and repeat the same task."))
            if let value=review.trial.before {
                Text(t("原并发数 ","Original workers ")+String(value)).monospacedDigit()
            }
            if state == .confirm {
                Toggle(t("已重新选中原基准应用","I reselected the original app"),isOn:$confirmedOriginal)
            } else if state != .ready {
                Text(t("请返回性能监控，按原基准选择应用及观察范围。","Match the original app and scope in Performance.")).foregroundStyle(.orange)
            }
            Button(t("开始第三轮复核","Record follow-up")) {
                history.begin(baseline.workload,repeating:baseline,change:.repeatOnly,confirmed:confirmedOriginal,recovery:review.trial.id)
                if history.retest?.recovery == review.trial.id { dismiss() } else { startedFailed = true }
            }.disabled(history.start != nil || history.paused || history.saveError ||
                       (state != .ready && !(state == .confirm && confirmedOriginal))).buttonStyle(.borderedProminent)
        }
    }
    private func close() {
        if dirty { discardEdits = true } else { dismiss() }
    }
    private var run:SessionSummary { history.records.first { $0.id == selected.id } ?? selected }
    private var old:SessionSummary? { history.records.first { $0.id == run.context?.baseline } }
    private func referenceLabel(_ old:SessionSummary)->String {
        let date=old.id.formatted(date:.abbreviated,time:.standard)
        let change=run.context?.change?.name(lang) ?? "—"
        let units=String(old.context?.units ?? 0)
        return lang.t("对照 ","Reference ")+[date,change,units].joined(separator:"  ·  ")
    }
    private var locked:Bool { history.records.contains { $0.context?.baseline == run.id } || history.retest?.baseline == run.id || history.pendingRestore?.baseline == run.id }
    private var dirty:Bool { amount != (run.context?.units.map(String.init) ?? "") || matched != (run.context?.matched ?? false) }
    private var valid:Bool { amount.count <= 10 && amount.utf8.allSatisfy { (48...57).contains($0) } && Int(amount).map(WorkContext.valid) == true }
    private var evidence:String {
        let s = run, t = lang.t
        let time = s.activeSeconds.map { String(format:"%.1f s",$0) } ?? "—"
        let thermal = s.thermalSamples.flatMap { $0 > 0 ? "\(s.thermalAlerts ?? 0)/\($0)" : nil } ?? "—"
        let pressure = s.knownPressure > 0 ? "\(s.elevated)/\(s.knownPressure)" : "—"
        let duration=s.context?.recordedSeconds.map { t("录制用时 ","Recorded ")+String(format:"%.2f s",$0)+"   ·   " } ?? ""
        return [duration+t("有效采样 ","Sampled ")+time,t("内存压力升高 ","Memory alerts ")+pressure,
                t("温控警告 ","Thermal alerts ")+thermal,t("间断 ","Gaps ")+(s.gaps.map(String.init) ?? "—")].joined(separator:"   ·   ")
    }
    private var outcome:String {
        let t = lang.t
        if run.context?.baseline == nil && run.context?.units != nil {
            return t("工作量已保存。复测时请使用相同的输入和步骤。","Amount saved. Repeat with the same input and steps.")
        }
        guard let r = WorkResult(run,old) else { return ReviewGate.check(run,old).message(lang) }
        if let old,let issue=ReviewIssue.issue([old,run],in:history.records) {return issue.message(lang)}
        let energy = r.energyPercent.map { String(format:"%+.1f%%",$0) } ?? t("覆盖不足","Incomplete")
        let cost = r.joulesPerUnit.map { String(format:"%.4g J",$0) } ?? "—"
        let label = run.context?.recordedSeconds == nil ? t("采样时长 %+.1f%%","Sample time %+.1f%%") : t("录制用时 %+.1f%%","Recorded time %+.1f%%")
        return String(format:label,r.timePercent)+"   ·   "+t("封装能耗 ","Package energy ")+energy+"   ·   "+t("每单位 ","Per unit ")+cost
    }
    var body: some View {
        let t = lang.t
        let finding = AppDiagnosis(run)
        let summary = drift == nil ? finding.message(run,lang) :
            t("本次读数只能说明这一轮的负载。请检查缓存状态和后台活动。","These readings describe one run. Check cache state and background activity.")
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(run.workload.name(lang),systemImage:"chart.bar.xaxis").font(.title2.bold())
                Spacer()
                Text(run.id.formatted(date:.abbreviated,time:.standard)).foregroundStyle(.secondary)
            }
            ScrollView {
            VStack(alignment:.leading,spacing:12) {
            RestoreReminder(lang:lang,history:history)
            if let series=SeriesReview(history.records,latest:run) {
                SeriesPanel(lang:lang,result:series)
            }
            if !dirty,history.pendingRestore==nil,!history.restoreError,let drift { newBaseline(drift) }
            Card(title:t("本次观察","Findings"),icon:"stethoscope",tint:.teal) {
                Text(summary).fixedSize(horizontal:false,vertical:true)
                if let policy=run.powerPolicy {
                    Label(policy.label(lang),systemImage:"bolt.circle")
                        .font(.callout).foregroundStyle(policy.changed ? Color.orange : Color.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                if let usage = run.appUsage {
                    Label(usage.evidence(lang),systemImage:"app").monospacedDigit().font(.callout).fixedSize(horizontal:false,vertical:true)
                } else if run.appRequested == true {
                    Text(t("所选应用缺少连续读数，只分析全机数据。","Selected app has no continuous readings. System metrics only.")).foregroundStyle(.orange)
                }
                if run.context?.stampLost==true {
                    Label(t("无法连续核实程序，请重新建立基准。","App check failed. Create a new baseline."),systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                } else if run.context?.stamp != nil {
                    Label(t("已保存本组程序校验值。重新打开后请选回原应用，再核对任务。","App check saved for this series. Reselect the original app and verify the task when reopening."),systemImage:"checkmark.circle")
                }
                if let relay=run.appUsage?.indirect {
                    if relay.gaps>0 {
                        Label(t("中间程序或接收方发生变化。等两者稳定后重新建立基准。",
                                "The intermediary or recipient changed. Record a new baseline once both settle."),
                              systemImage:"exclamationmark.circle").foregroundStyle(.orange)
                    } else if relay.pairs==0 {
                        Text(t("未确认第二次启动。若任务交给已运行的应用，请单独选择接收方录制。",
                               "No second launch was confirmed. Record the recipient separately if it was already running."))
                    } else {
                        Text(t("两次启动均可核对。请固定发起方、中间程序和接收方，保持同一任务顺序。",
                               "Both launches were verified. Keep all three apps and their task order the same."))
                    }
                }
                if let hint=run.appUsage?.direct?.guidance(lang) {
                    Label(hint,systemImage:"arrow.up.forward.app").font(.callout).fixedSize(horizontal:false,vertical:true)
                }
                if let usage = run.appUsage, usage.includesHelpers, let helper = usage.helperCPU {
                    let share = usage.averageCPU > 0 ? 100 * helper / usage.averageCPU : nil
                    if let share, (usage.helperPartial ?? 0) == 0, run.coveredApp {
                        ProgressView(value:max(0,min(100,share)),total:100) {
                            Text(String(format:t("辅助进程占已观测 CPU 时间的 %.0f%%","Helpers accounted for %.0f%% of measured CPU time"),share))
                        }.tint(.indigo)
                        if share >= 50 {
                            Text(t("辅助进程占用的 CPU 时间更多。复测时请继续包含辅助进程。","Helpers used most of the CPU time. Include them in the retest as well.")).font(.callout)
                        }
                    }
                }
                Text(evidence).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                if let navigate, XeHost.current.isIntel {
                    HStack {
                        Button(t("电源与散热","Power & Thermals")) { dismiss(); navigate(.enhance) }
                        Button(t("本机概览","Overview")) { dismiss(); navigate(.overview) }
                    }.disabled(dirty)
                }
            }
            Card(title:t("工作量与结果","Work and results"),icon:"list.number",tint:.blue) {
                if let old {
                    Text(referenceLabel(old))
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text(run.workload.unit(lang))
                    TextField(t("整数","Integer"),text:$amount).frame(width:118).disabled(locked)
                    Button(t("保存工作量","Save amount")) {
                        if let n = Int(amount) {
                            failed = !history.annotate(run.id,units:n,matched:matched)
                            if !failed { amount = String(n) }
                        }
                        copied = false
                    }.disabled(!valid || !dirty)
                    if locked { Text(t("已有复测，数量已锁定","Locked by a retest")).font(.caption) }
                }
                if old != nil {
                    Toggle(t("除所选调整外，应用、输入、质量、起止步骤和其他设置一致","Same app, input, quality, start/end steps and settings except the chosen change"),isOn:$matched)
                }
                if failed { Text(t("未保存，请检查原记录。","Could not save. Check the reference.")).foregroundStyle(.orange) }
                if dirty {
                    Text(valid ? t("保存工作量后更新结果。","Save to update results.") : t("请填写 1 到 10 亿之间的整数。","Enter an integer from 1 to 1 billion.")).foregroundStyle(.secondary)
                } else {
                    if let plan = run.context?.plan, let a = plan.before, let b = plan.after {
                        Text(t("并发任务数 ","Workers ")+"\(a) → \(b)")
                    }
                    Text(outcome).font(.headline).monospacedDigit().fixedSize(horizontal:false,vertical:true)
                }
            }
            if !dirty, let result = WorkResult(run,old) {
                if let a = old?.appUsage, let b = run.appUsage {
                    Text(String(format:b.includesHelpers
                        ? t("应用合计 CPU 秒 %.1f → %.1f   ·   读写总量 %.1f → %.1f MiB","App CPU seconds %.1f → %.1f   ·   Total I/O %.1f → %.1f MiB")
                        : t("主进程 CPU 秒 %.1f → %.1f   ·   读写总量 %.1f → %.1f MiB","Main process CPU seconds %.1f → %.1f   ·   Total I/O %.1f → %.1f MiB"),
                        a.averageCPU*a.seconds/100,b.averageCPU*b.seconds/100,a.readMiB+a.writtenMiB,b.readMiB+b.writtenMiB)).monospacedDigit()
                }
                if drift == nil,let old,ReviewIssue.issue([old,run],in:history.records)==nil {
                    Text(result.advice(run,lang))
                }
            }
            if let followUp { afterRestore(followUp) }
            if !dirty,history.pendingRestore==nil,!history.restoreError,
               let reusable,let original=reusable.before,let adjusted=reusable.after {
                Text(t("用这次恢复记录继续原任务。再试同一并发数，然后恢复并复测，核对两次试用是否一致。","Continue from this restoration. Try the same worker count again, restore and recheck consistency."))
                    .fixedSize(horizontal:false,vertical:true)
                Button(t("填入上次并发数 ","Reuse previous workers ")+"\(original) → \(adjusted)") {
                    change = .concurrency
                    before=String(original);after=String(adjusted)
                }
            }
            Divider()
            if let restrictedAppend {
                if drift == nil {Text(restrictedAppend.reason(lang)).foregroundStyle(.orange)}
                Toggle(t("仍在原组追加读数，仅供核对","Append readings to the original series for inspection only"),isOn:$appendReading)
            }
            Picker(t("下次只调整","Next change"),selection:$change) {
                ForEach(WorkChange.allCases,id:\.self) { Text($0.name(lang)).tag($0) }
            }.frame(maxWidth:370)
            if change == .concurrency {
                HStack {
                    Text(t("并发数","Workers"))
                    TextField(t("原值","Original"),text:$before).frame(width:85)
                    Image(systemName:"arrow.right")
                    TextField(t("试用值","Trial"),text:$after).frame(width:85)
                    if let n=Int(before), (2...256).contains(n), history.pendingRestore == nil {
                        Button(t("试用 \(n-1)","Try \(n-1)")) { after=String(n-1) }
                            .help(t("仅填写试用值，不会修改应用设置。","Only fills in the trial value. No settings are changed."))
                    } else {
                        Text(t("1–256，两个值需不同","1–256, distinct values")).foregroundStyle(.secondary)
                    }
                }
            }
            if run.observesApp && !run.coveredApp {
                Text(t("应用记录不完整，请返回性能页重新记录。","Incomplete app data. Start a new recording in Performance."))
            } else if history.binding(run) == .scope {
                Text(run.appUsage?.scope == .withRelays
                     ? t("请选择「另看同组服务」并打开「再跟踪一层外部启动」。","Select Show services too and enable Follow one more external launch.")
                     : run.appUsage?.scope == .withServices
                     ? t("请切换到「另看同组服务」再复测。","Select Show services too to match this run.")
                     : run.appUsage?.includesHelpers == true
                     ? t("请在性能页切换到包含辅助进程，再复测。","Include helpers in Performance to match this run.")
                     : t("请在性能页切换到仅主进程，再复测。","Select main process only in Performance to match this run.")).foregroundStyle(.orange)
            } else if history.binding(run) == .identity {
                Text(t("程序或连接对象与基准不符。选回原来的程序和连接对象，若已更新或无法核实，请重新建立基准。","Program or peer does not match. Reselect both, or create a new baseline after an update or failed check.")).foregroundStyle(.orange)
            } else if history.binding(run) == .confirm {
                Toggle(run.context?.stamp != nil
                       ? t("程序校验通过。我已确认同一任务和输入。","App check passed. I confirmed the same task and input.")
                       : t("已重新选中原应用。此基准未保存程序校验值。","I reselected the same app. This baseline has no app check."),isOn:$confirmed)
            } else if history.binding(run) != .ready {
                Text(run.observesApp ? t("请返回性能页选中原进程。若应用已重启，请重新选择并确认。","Select the original process in Performance. If it restarted, reselect and confirm.") : t("本次只记录全机。请先取消应用选择。","System baseline. Clear app selection first.")).foregroundStyle(.orange)
            }
            if startedFailed { Text(t("未能开始，请重新检查应用和恢复记录。","Could not start. Check app selection and recovery note.")).foregroundStyle(.orange) }
            if history.pendingRestore != nil && prepared == nil {
                Text(t("请先处理上方的恢复提醒。","Resolve the pending change above first.")).foregroundStyle(.orange)
            }
            Group {
                if prepared != nil {
                    Text(t("恢复提醒已保存。请手动调整后点「开始复测」。","Recovery note saved. Apply the change manually, then start the retest."))
                } else if restrictedAppend != nil {
                    Text(t("要验证收益，请使用上次恢复记录中的「录制新基准」。","To assess benefits, record a fresh baseline from the latest restoration."))
                } else if change == .repeatOnly {
                    Text(t("保持原设置，开始复测后重复同一任务。","Keep the same settings and repeat the task after starting the retest."))
                } else {
                    Text(t("调整前先保存恢复提醒，再手动修改一项设置。开始复测只记录数据。",
                           "Save the recovery note before changing one setting manually. Retest starts recording only."))
                }
            }.font(.caption).foregroundStyle(.secondary)
            Button(retestLabel) {
                if change != .repeatOnly, prepared == nil, let plan {
                    startedFailed = !history.prepare(plan)
                    return
                }
                history.begin(run.workload,repeating:run,change:change,plan:prepared,confirmed:confirmed,recovery:recoveryID)
                if history.retest?.baseline == run.id { dismiss() } else { startedFailed = true }
            }.disabled(!canStart).buttonStyle(.borderedProminent)
            }.padding(.horizontal,4).padding(.vertical,3)
            }
            HStack {
                Button(copied ? t("已复制","Copied") : t("复制诊断","Copy review")) {
                    copyToClipboard([run.workload.name(lang),run.id.formatted(),evidence,run.appUsage?.evidence(lang) ?? "",summary,
                                    run.workload.unit(lang)+" "+amount,old?.id.formatted() ?? "",run.context?.change?.name(lang) ?? "",outcome,
                                    drift?.reason(lang) ?? "",drift?.instructions(run.workload,lang) ?? ""].filter{!$0.isEmpty}.joined(separator:"\n"))
                    copied = true
                }.disabled(dirty)
                Spacer()
                Button(t("完成","Done")) { close() }.keyboardShortcut(.defaultAction)
                    .confirmationDialog(t("放弃未保存的工作量修改？","Discard unsaved workload changes?"),isPresented:$discardEdits) {
                        Button(t("放弃修改","Discard changes"),role:.destructive) { dismiss() }
                    }
            }
        }.padding(20).frame(width:660,height:610)
        .onAppear {
            amount = run.context?.units.map(String.init) ?? ""
            matched = run.context?.matched ?? false
            if let item = history.pendingRestore, item.baseline == run.id {
                change = item.change
                before = item.before.map(String.init) ?? ""
                after = item.after.map(String.init) ?? ""
            } else if drift != nil || RestorationReview(history.decision,history.records)?.baseline.id == run.id {
                change = .repeatOnly
            } else { change = history.pendingRestore == nil ? finding.recommendation(run) : .repeatOnly }
        }.interactiveDismissDisabled(dirty)
        .onExitCommand { close() }
    }
    private var retestLabel:String {
        let t=lang.t
        if recoveryID != nil {return t("恢复后复核","Check after restoration")}
        if change != .repeatOnly,prepared == nil {return t("先保存恢复提醒","Save recovery note")}
        if restrictedAppend != nil {return t("仅追加读数","Append readings only")}
        return t("开始复测","Start retest")
    }
}
