import Foundation
import Darwin

func kernelPowerLimitW() -> Int? {
    guard XeHost.current.isIntel else { return nil }
    guard let watts = Int(sys("debug.xe_power_limit_w")), watts > 0 else { return nil }
    return watts
}

func measurePackagePowerW(windowMs: UInt32 = 150) -> Double? {
    guard XeHost.current.isIntel else { return nil }
    guard let first = UInt64(sys("debug.xe_pkg_energy_uj")) else { return nil }
    let start = DispatchTime.now().uptimeNanoseconds
    // Split long windows to avoid overflowing usleep's microsecond argument.
    var remaining = UInt64(windowMs) * 1000
    while remaining > 0 {
        let chunk = min(remaining, 999_999)
        usleep(UInt32(chunk))
        remaining -= chunk
    }
    guard let last = UInt64(sys("debug.xe_pkg_energy_uj")) else { return nil }
    let end = DispatchTime.now().uptimeNanoseconds
    guard last >= first, end > start else { return nil }
    return Double(last - first) / 1e6 / (Double(end - start) / 1e9)
}

enum PowerProfile: String, CaseIterable, Sendable {
    case quiet, balanced, turbo

    var watts: Int {
        switch self {
        case .quiet: return 45
        case .balanced: return 105
        case .turbo: return 165
        }
    }

    static func exact(_ watts: Int) -> Self? {
        allCases.first { $0.watts == watts }
    }
}

// Newer macOS builds may print "powermode" instead of "lowpowermode".
// Leave other values (e.g. High Power Mode) alone.
func lowPowerMode(in output: String) -> Int? {
    for line in output.split(separator: "\n") {
        let fields = line.split(whereSeparator: { $0.isWhitespace })
        guard fields.count >= 2, fields[0] == "lowpowermode" || fields[0] == "powermode" else { continue }
        guard let value = Int(fields[1]), value == 0 || value == 1 else { return nil }
        return value
    }
    return nil
}

enum Supply: String, Sendable {
    case ac = "-c", battery = "-b"
    var name: String { self == .ac ? "AC Power" : "Battery Power" }
    static func parse(_ text:String) -> Self? {
        guard let first = text.split(separator:"\n").first else { return nil }
        if first.contains("'AC Power'") { return .ac }
        if first.contains("'Battery Power'") { return .battery }
        return nil
    }
    static func read() -> Self? { parse(runTool("/usr/bin/pmset",["-g","batt"])) }
}

// Only expose policies actually reported by pmset for this supply.
struct SleepPolicy: Equatable, Sendable {
    enum Key:String, Sendable {
        case lowpowermode, powermode, displaysleep, womp
        func accepts(_ value:Int) -> Bool {
            self == .displaysleep ? [0,1,2,3,5,10,15,20,30,60].contains(value) : (0...1).contains(value)
        }
    }
    let source:Supply
    var values:[Key:Int]
    static func parse(_ text:String)->[Self] {
        var policies=[Self]()
        var source:Supply?
        for line in text.split(separator:"\n") {
            let name=line.trimmingCharacters(in:.whitespaces)
            if name.hasSuffix(":") {
                source=[Supply.battery,.ac].first { $0.name+":" == name }
                if let source { policies.append(Self(source:source,values:[:])) }
                continue
            }
            let fields=name.split(whereSeparator:\.isWhitespace)
            guard source != nil, fields.count==2,let key=Key(rawValue:String(fields[0])),
                  let value=Int(fields[1]),value>=0 else { continue }
            policies[policies.count-1].values[key]=value
        }
        return policies.filter { p in !p.values.isEmpty && policies.filter { $0.source==p.source }.count==1 }
    }
    static func read()->[Self] { parse(runTool("/usr/bin/pmset",["-g","custom"])) }
    func command(_ key:Key,_ target:Int)->String? {
        guard let old=values[key],old != target,key.accepts(target),
              key == .displaysleep || key.accepts(old) else { return nil }
        let match = "/usr/bin/pmset -g custom | /usr/bin/awk '/:$/ {active=($0==\"\(source.name):\")} active && $1==\"\(key.rawValue)\" {print $2}'"
        return "[ \"$(\(match))\" = \"\(old)\" ] && /usr/bin/pmset \(source.rawValue) \(key.rawValue) \(target)"
    }
    func change(_ key:Key,_ target:Int)->Bool {
        guard let shell=command(key,target) else { return false }
        let task=Process()
        task.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
        task.arguments=["-e","do shell script \""+shell.replacingOccurrences(of:"\"",with:"\\\"")+"\" with administrator privileges"]
        task.standardOutput=FileHandle.nullDevice
        task.standardError=FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationStatus==0
    }
}

enum PowerSetting: Sendable, Hashable {
    case pl1(Int)
    case lowPower(Bool)
    case unavailable

    static func read() -> Self {
        if let watts = kernelPowerLimitW() { return .pl1(watts) }
        let output = runTool("/usr/bin/pmset", ["-g"])
        guard let value = lowPowerMode(in: output) else { return .unavailable }
        return .lowPower(value == 1)
    }

    var description: String {
        switch self {
        case .pl1(let watts):
            let name = PowerProfile.exact(watts)?.rawValue.capitalized ?? "Custom"
            return "\(name) (PL1 \(watts) W)"
        case .lowPower(let enabled):
            return "Low Power Mode \(enabled ? "On" : "Off") (active power source)"
        case .unavailable:
            return "Power controls unavailable"
        }
    }

    // Only fixed paths and preset values can enter the authorization prompt.
    var command: [String]? { command(on:nil) }
    func command(on source:Supply?) -> [String]? {
        switch self {
        case .pl1(let watts) where PowerProfile.exact(watts) != nil:
            return ["/usr/sbin/sysctl", "-w", "debug.xe_power_limit_w=\(watts)"]
        case .lowPower(let enabled):
            guard let source else { return nil }
            return ["/usr/bin/pmset", source.rawValue, "lowpowermode", enabled ? "1" : "0"]
        default:
            return nil
        }
    }

    func canApply(_ target: Self) -> Bool {
        guard self != target else { return false }
        switch (self, target) {
        case (.pl1, .pl1): return target.command != nil
        case (.lowPower, .lowPower): return true
        default: return false
        }
    }
}

// The installed driver only writes a pair of equal watt limits. Preserve the
// original pair in the GUI journal and reject a lossy or stale transition.
struct LimitPair: Sendable, Equatable {
    let long, short: Int
    let locked: Bool

    static func capture() -> Self? {
        guard let live = kernelPowerLimitW() else { return nil }
        let data = gpuProperties()
        guard let one = (data["XePowerPL1W"] as? NSNumber)?.intValue, one == live,
              let two = (data["XePowerPL2W"] as? NSNumber)?.intValue,
              let lock = (data["XePowerLocked"] as? NSNumber)?.boolValue else { return nil }
        return Self(long:one, short:two, locked:lock)
    }
    var reversible: Bool { !locked && long == short && (25...253).contains(long) }
}

struct PowerReceipt: Sendable, Equatable {
    let original: LimitPair
    let applied: Int
    init?(before:LimitPair, target:Int, after:LimitPair, previous:Self? = nil) {
        guard before.reversible, after.reversible, PowerProfile.exact(target) != nil,
              after.long == target, target != before.long else { return nil }
        if let previous, previous.applied == before.long { original = previous.original }
        else { original = before }
        guard original.long != target else { return nil }
        applied = target
    }
    func restoreCommand(current:LimitPair?) -> [String]? {
        guard let current, current.reversible, current.long == applied, original.reversible else { return nil }
        return ["/usr/sbin/sysctl","-w","debug.xe_power_limit_w=\(original.long)"]
    }
}

enum PowerOutcome: Sendable {
    case verified, readbackMismatch, failed, stale, notStarted

    static func check(exit: Int32, target: PowerSetting, readback: PowerSetting) -> Self {
        guard exit == 0 else { return .failed }
        if case .lowPower = target { return readback == target ? .verified : .readbackMismatch }
        return readback == target && target.command != nil ? .verified : .readbackMismatch
    }
}

private func changePower(from before: PowerSetting, to target: PowerSetting, prompt: Bool,
                         restore:PowerReceipt? = nil, supply:Supply? = nil)
    -> (PowerOutcome, PowerSetting, LimitPair?, LimitPair?) {
    let current = PowerSetting.read()
    func outdated() -> (PowerOutcome, PowerSetting, LimitPair?, LimitPair?) {
        if case .pl1 = before { return (.stale,current,nil,LimitPair.capture()) }
        return (.stale,current,nil,nil)
    }
    guard current == before else { return outdated() }
    var initial:LimitPair?
    let command:[String]
    let precondition:String
    switch (before,target) {
    case (.pl1(let watts), .pl1(let next)):
        guard let pair = LimitPair.capture(), pair.reversible, pair.long == watts else { return outdated() }
        initial = pair
        if let restore {
            guard next == restore.original.long, let safe = restore.restoreCommand(current:pair) else { return outdated() }
            command = safe
        } else {
            guard before.canApply(target), let safe = target.command else { return outdated() }
            command = safe
        }
        if next > watts && [.critical,.serious].contains(ProcessInfo.processInfo.thermalState) {
            return (.notStarted,current,initial,initial)
        }
        // Re-check the live integer limit *after* the authorization dialog.
        precondition = "/usr/sbin/sysctl -n debug.xe_power_limit_w | /usr/bin/grep -qx '\(watts)'"
    case (.lowPower(let old),.lowPower):
        guard let supply, Supply.read() == supply, before.canApply(target),
              let safe = target.command(on:supply) else { return outdated() }
        command = safe
        precondition = "/usr/bin/pmset -g batt | /usr/bin/head -1 | /usr/bin/grep -Fq '\(supply.name)' && /usr/bin/pmset -g | /usr/bin/awk '$1 == \"lowpowermode\" || $1 == \"powermode\" {print $2}' | /usr/bin/grep -qx '\(old ? 1 : 0)'"
    default: return outdated()
    }
    let task = Process()
    if prompt {
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let shell = (precondition + " && " + command.joined(separator:" ")).replacingOccurrences(of:"\"",with:"\\\"")
        task.arguments = ["-e", "do shell script \"\(shell)\" with administrator privileges"]
    } else {
        guard geteuid() == 0 else { return (.notStarted,current,initial,initial) }
        task.executableURL = URL(fileURLWithPath: command[0])
        task.arguments = Array(command.dropFirst())
    }
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return (.notStarted,current,initial,initial) }
    task.waitUntilExit()
    let actual = PowerSetting.read()
    let updated = initial == nil ? nil : LimitPair.capture()
    guard task.terminationStatus == 0 else { return (.failed,actual,initial,updated) }
    if case .pl1(let expected) = target {
        return (actual == target && updated?.long == expected && updated?.short == expected && updated?.reversible == true ? .verified : .readbackMismatch, actual,initial,updated)
    }
    return (supply == Supply.read() && actual == target ? .verified : .readbackMismatch,actual,nil,nil)
}

func currentPowerProfile() -> String {
    let setting = PowerSetting.read()
    var lines = ["Current Power Profile: \(setting.description)"]
    if case .pl1 = setting {
        if let live = measurePackagePowerW() {
            lines.append(String(format: "Live CPU Package Power: %.1f W (RAPL MSR 0x611)", live))
        }
    } else if case .lowPower = setting {
        lines.append("Only Low Power Mode is available. Quiet enables it, Balanced and Turbo disable it.")
    }
    if XeHost.current.isIntel {
        lines += ["SMC \(String(cString: xeSMCSensors()))", hfiStatus()]
    }
    return lines.joined(separator: "\n")
}

func applyPowerProfile(_ profile: PowerProfile) throws -> String {
    func failure(_ message: String) -> NSError {
        NSError(domain:"XeControl.Power", code:1, userInfo:[NSLocalizedDescriptionKey:message])
    }
    let before = PowerSetting.read()
    let target: PowerSetting
    switch before {
    case .pl1: target = .pl1(profile.watts)
    case .lowPower: target = .lowPower(profile == .quiet)
    case .unavailable: throw failure("Power controls unavailable. No changes made.")
    }
    let preview = "\(before.description) → \(target.description)"
    guard geteuid() == 0 else {
        throw failure("\(preview)\nAdministrator permission required. No changes made. Use the verified XeControl app to authorize a change.")
    }
    guard before != target else { return "Already set to \(target.description). No changes made." }
    let (result, actual, _, _) = changePower(from: before, to: target, prompt: false, supply: Supply.read())
    let summary: String
    switch result {
    case .verified: summary = "Verified"
    case .notStarted: summary = "Not started. Check thermal state and permissions"
    case .stale: summary = "Limits changed or not reversible. No changes made"
    case .failed: summary = "Command failed. Check permissions and hardware support"
    case .readbackMismatch: summary = "Readback unavailable or mismatched"
    }
    let message = "\(preview)\n\(summary). Readback: \(actual.description)"
    guard case .verified = result else { throw failure(message) }
    return message
}

#if XE_GUI
import SwiftUI

// SwiftUI's menu picker sizes its bezel to the longest option, even in a fixed frame.
private struct SleepPicker: NSViewRepresentable {
    let options: [(Int,String)]
    @Binding var value:Int
    @Environment(\.isEnabled) private var enabled

    @MainActor final class Coordinator: NSObject {
        var value:Binding<Int>
        init(_ value:Binding<Int>) { self.value = value }
        @objc func select(_ sender:NSPopUpButton) {
            guard let item = sender.selectedItem else { return }
            value.wrappedValue = item.tag
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($value) }
    func makeNSView(context:Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame:.zero,pullsDown:false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.select(_:))
        return button
    }
    func updateNSView(_ button:NSPopUpButton,context:Context) {
        context.coordinator.value = $value
        button.isEnabled = enabled
        if button.itemArray.map(\.title) != options.map({ $0.1 }) {
            button.removeAllItems()
            for (tag,title) in options {
                button.addItem(withTitle:title)
                button.lastItem?.tag = tag
            }
        }
        button.selectItem(withTag:value)
    }
}

struct PowerProfileCard: View {
    @ObservedObject var session:PowerSession
    @State private var pair:LimitPair?
    @State private var closing:PowerEntry?
    @State private var supply:Supply?
    @State private var policies=[SleepPolicy]()
    let refresh: () -> Void
    let lang: Lang
    @Binding var suggestion: PowerProfile?
    private let _current = State<PowerSetting?>(initialValue: nil)
    private let _target = State<PowerSetting>(initialValue: .unavailable)
    private let _live = State<Double?>(initialValue: nil)
    private let _message = State(initialValue: "")
    private let _generation = State(initialValue: 0)

    private func kernelMode(_ current:PowerSetting) -> Bool {
        if case .pl1 = current { return true }
        return false
    }

    private func display(_ value: PowerSetting) -> String {
        switch value {
        case .pl1(let watts):
            let name: String
            switch PowerProfile.exact(watts) {
            case .quiet: name = lang.t("安静", "Quiet")
            case .balanced: name = lang.t("均衡", "Balanced")
            case .turbo: name = lang.t("极速", "Turbo")
            case nil: name = lang.t("自定义", "Custom")
            }
            return "\(name) \(watts) W"
        case .lowPower(let on): return on ? lang.t("开启", "On") : lang.t("关闭", "Off")
        case .unavailable: return lang.t("无法读取", "Unavailable")
        }
    }

    private func apply(_ before: PowerSetting, _ target: PowerSetting, restoring:PowerReceipt? = nil) {
        guard !session.busy else { return }
        if case .pl1(let watts) = target {
            guard let pair, .pl1(pair.long) == before, session.prepare(pair,target:watts,restoring:restoring) else {
                _message.wrappedValue = lang.t("功耗记录或当前值已变。请刷新后再试。","Power record or limits changed. Recheck before trying again.")
                return
            }
        }
        let source = supply
        _generation.wrappedValue += 1
        session.busy = true
        _message.wrappedValue = ""
        Task {
            let (result, actual, _, updated) = await Task.detached {
                changePower(from:before,to:target,prompt:true,restore:restoring,supply:source)
            }.value
            pair = updated
            if case .pl1 = target { session.finish(result, actual:updated) }
            refresh()
            let summary: String
            switch result {
            case .verified: summary = lang.t("读回已确认", "Readback verified")
            case .notStarted: summary = lang.t("未执行，请核对散热状态与授权工具。","Not started. Check thermal state and authorization tools.")
            case .stale: summary = lang.t("设置已变化或两个功率上限无法安全恢复，未写入", "Setting changed externally. Skipped")
            case .failed: summary = lang.t("授权取消或应用失败", "Authorization cancelled or command failed")
            case .readbackMismatch: summary = lang.t("读回与目标不符或不可用", "Readback differs or is unavailable")
            }
            let detail = lang.t("之前 \(display(before)) · 目标 \(display(target)) · 读回 \(display(actual))",
                                "Before \(display(before)) · Requested \(display(target)) · Read back \(display(actual))")
            _message.wrappedValue = "\(summary) · \(detail)"
            _current.wrappedValue = actual
            _target.wrappedValue = actual
            session.busy = false
        }
    }

    private func change(_ policy:SleepPolicy,_ key:SleepPolicy.Key,_ value:Int) {
        guard !session.busy,policy.command(key,value) != nil else { return }
        _generation.wrappedValue += 1
        session.busy=true
        _message.wrappedValue=""
        Task {
            let (success,fresh) = await Task.detached {
                let ok=policy.change(key,value)
                return (ok,SleepPolicy.read())
            }.value
            policies=fresh
            let matches=fresh.first(where:{ $0.source==policy.source })?.values[key]==value
            _message.wrappedValue=success && matches ? lang.t("已应用并确认","Applied and verified") :
                lang.t("未确认更改，请检查授权和当前设置。","Change unconfirmed. Check authorization and current settings.")
            session.busy=false
            refresh()
        }
    }

    private func row<V:View>(_ icon:String,_ title:String,_ detail:String,@ViewBuilder _ control:()->V)->some View {
        VStack(spacing:10) {
            Divider()
            HStack(spacing:12) {
                Image(systemName:icon).foregroundStyle(XeUI.brand).frame(width:26,height:26)
                    .background(XeUI.brand.opacity(0.09),in:RoundedRectangle(cornerRadius:7))
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).fontWeight(.medium)
                    if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                control().frame(width:156,alignment:.trailing).accessibilityLabel(title)
            }.frame(minHeight:32)
        }
    }

    @ViewBuilder private func sleepRows(_ current:PowerSetting) -> some View {
        let t=lang.t
        if !kernelMode(current) {
            ForEach(policies,id:\.source) { policy in
                let battery=policy.source == .battery
                let key:SleepPolicy.Key=policy.values[.powermode] != nil ? .powermode : .lowpowermode
                if let mode=policy.values[key] {
                    row(battery ? "battery.75" : "powerplug",battery ? t("使用电池","On battery") : t("连接电源适配器","Power adapter"),
                        mode==1 ? t("降低峰值性能，减少发热并延长续航","Lower peak performance to reduce heat and save energy") :
                        mode==0 ? t("根据负载平衡性能与能耗","Balance performance and power use") : t("由系统管理","Managed by macOS")) {
                        if key.accepts(mode) {
                            SleepPicker(options:[(0,t("自动","Automatic")),(1,t("低电量","Low Power"))],
                                        value:Binding(get:{mode},set:{change(policy,key,$0)}))
                        } else { Text(t("系统设置","System Settings")).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        if let policy=policies.first(where:{ $0.source==supply }) {
            let source=policy.source == .battery ? t("电池供电","On battery") : t("接入电源","On AC power")
            if let minutes=policy.values[.displaysleep] {
                row("display",t("闲置时关闭显示器","Turn display off when idle"),source) {
                    let times = Set([1,2,3,5,10,15,20,30,60,minutes]).sorted().filter { $0 > 0 }
                    let options = times.map { ($0,t("\($0) 分钟后","After \($0) min")) }
                    SleepPicker(options:options + [(0,t("永不","Never"))],
                                value:Binding(get:{minutes},set:{change(policy,.displaysleep,$0)}))
                }
            }
            if let wake=policy.values[.womp],wake==0 || wake==1 {
                row("wifi",t("唤醒以供网络访问","Wake for network access"),source+t(" · 允许网络请求唤醒电脑"," · Allow network requests to wake this Mac")) {
                    Toggle("",isOn:Binding(get:{wake==1},set:{change(policy,.womp,$0 ? 1 : 0)})).labelsHidden().toggleStyle(.switch)
                }
            }
        }
    }

    private func powerReading(_ title:String,_ value:String?) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value ?? lang.t("暂无读数","Unavailable"))
                .font(.system(size:16,weight:.semibold,design:.rounded)).monospacedDigit()
                .foregroundStyle(value == nil ? Color.secondary : Color.primary)
        }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }

    @ViewBuilder private func controls(_ current: PowerSetting) -> some View {
        let target = _target.wrappedValue
        switch current {
        case .pl1(let watts):
            HStack(spacing: 16) {
                powerReading(lang.t("当前 PL1 上限","Current PL1 limit"),display(current))
                Divider()
                powerReading(lang.t("驱动上报 PL2","Reported PL2"),pair.map { "\($0.short) W" })
                Divider()
                powerReading(lang.t("实时封装功耗","Live package power"),_live.wrappedValue.map { String(format:"%.1f W",$0) })
            }.fixedSize(horizontal:false,vertical:true)
                .padding(12).background(XeUI.brand.opacity(0.06),in:RoundedRectangle(cornerRadius:XeUI.innerRadius))
            if let pair, pair.long != watts {
                Text(lang.t("驱动上报 PL1 为 \(pair.long) W，与当前上限不同。","Driver reports PL1 at \(pair.long) W, different from the current limit."))
                    .font(.callout).monospacedDigit()
            }
            if pair?.reversible != true {
                Label(lang.t("切档已暂停。驱动只能同时修改两个上限，需要先确认两者相同且可写。",
                             "Preset changes paused. The driver sets both limits together. Both must match and be writable."),
                      systemImage:"exclamationmark.triangle.fill")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                    .padding(10).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:XeUI.innerRadius))
            }
            if let receipt = session.receipt, receipt.restoreCommand(current:pair) != nil {
                Button(lang.t("授权恢复原值 \(receipt.original.long) W…","Restore limits to \(receipt.original.long) W…")) {
                    apply(current,.pl1(receipt.original.long),restoring:receipt)
                }
            }
            Picker(lang.t("目标档位", "Target preset"), selection: _target.projectedValue) {
                if PowerProfile.exact(watts) == nil {
                    Text(display(current)).tag(current)
                }
                ForEach(PowerProfile.allCases, id: \.self) { profile in
                    let setting = PowerSetting.pl1(profile.watts)
                    Text(display(setting)).tag(setting)
                }
            }.pickerStyle(.segmented)
            Text(lang.t("切换同时设置 PL1 和 PL2。PL2 来自驱动最近一次上报。核验后同次开机内最多 24 小时可恢复瓦数，不含底层控制位。",
                        "Presets set both limits. PL2 is the latest driver report. Verified wattage can be restored for up to 24 hours in this boot. Control bits are excluded."))
                .font(.caption).foregroundStyle(.secondary)
        case .lowPower where policies.contains(where:{ $0.values[.powermode] != nil || $0.values[.lowpowermode] != nil }):
            EmptyView()
        case .lowPower:
            if supply == nil { Text(lang.t("无法确认供电方式，已暂停切换。","Unknown power source. Changes paused.")) }
            Toggle(lang.t("低电量模式","Low Power Mode"),isOn:Binding(
                get:{ _target.wrappedValue == .lowPower(true) },
                set:{ _target.wrappedValue = .lowPower($0) }))
                .toggleStyle(.switch).disabled(supply == nil || session.busy)
            let source = supply == .ac ? lang.t("接入电源","AC power") :
                supply == .battery ? lang.t("电池供电","Battery") : lang.t("供电方式未知","Unknown power source")
            Text(lang.t("\(source) · 低电量模式\(display(current))。仅更改当前供电方式的设置。",
                        "\(source) · Low Power Mode \(display(current)). Changes apply to this power source only."))
                .font(.caption).foregroundStyle(.secondary)
        case .unavailable:
            Text(lang.t("无法读取电源设置。可前往系统设置查看电源选项。",
                        "Power settings unavailable. Check power options in System Settings."))
        }
        if current.canApply(target) {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text("\(display(current)) → \(display(target))").font(.callout.weight(.medium))
                    if case .pl1(let old) = current, case .pl1(let next) = target {
                        Text(lang.t("两个功耗上限各","Both limits ") +
                             String(format:"%+d W",next - old)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if session.busy { ProgressView().controlSize(.small) }
                Button(lang.t("应用更改…", "Apply Changes…")) { apply(current, target) }
                    .buttonStyle(.borderedProminent)
            }.disabled(kernelMode(current) ? pair?.reversible != true || !session.ready : supply == nil)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(lang.t("电源与睡眠","Power & Sleep")).font(.system(size:16,weight:.semibold))
                Spacer()
                if session.busy { ProgressView().controlSize(.small) }
                Label(lang.t("更改时由系统请求授权","macOS requests permission for changes"),systemImage:"lock").font(.callout).foregroundStyle(.secondary)
            }
            if let fault = session.fault {
                Label(fault == .busy ? lang.t("另一处正在操作，请稍后复查。","Another instance is busy. Recheck shortly.") :
                        lang.t("恢复记录有变化或无法读取。已暂停切档，请保留记录并核对当前值。","The record changed or is unreadable. Changes paused. Keep the file and check current limits."),
                      systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            } else if !session.bootKnown, kernelMode(_current.wrappedValue ?? .unavailable) {
                Text(lang.t("无法识别当前启动周期，暂停切档。","Cannot verify this system boot. Changes paused.")).foregroundStyle(.orange)
            } else if let entry = session.entry {
                Text(entry.summary(lang)).font(.callout).textSelection(.enabled)
                if entry.open && !session.busy {
                    Button(lang.t("关闭这条记录…","Close this record…")) { closing = entry }
                        .confirmationDialog(lang.t("确认已手动核对？关闭后不能再凭此记录恢复。","Checked manually? Closing this record removes the restore option."),
                                            isPresented:Binding(get:{ closing != nil },set:{ if !$0 { closing = nil } }),presenting:closing) { expected in
                            Button(lang.t("仅关闭记录，不修改功耗","Close without changing power"),role:.destructive) { session.closeNote(expected) }
                        }
                }
            }
            if let current = _current.wrappedValue {
                controls(current).disabled(session.busy)
                sleepRows(current).disabled(session.busy)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(lang.t("读取电源状态…", "Reading power settings…")).font(.callout).foregroundStyle(.secondary)
                }
            }
            if !_message.wrappedValue.isEmpty {
                Text(_message.wrappedValue).font(.caption).textSelection(.enabled)
            }
        }
        .xeCardSurface()
        .onChange(of:suggestion) { _, next in
            if let next, case .pl1 = _current.wrappedValue, !session.busy {
                _target.wrappedValue = .pl1(next.watts)
            }
            suggestion = nil
        }
        .onChange(of: _target.wrappedValue) { _, next in
            if next != _current.wrappedValue { _message.wrappedValue = "" }
        }
        .task {
            while !Task.isCancelled {
                if !session.busy {
                    let generation = _generation.wrappedValue
                    let (setting, power, limits, source, profiles) = await Task.detached {
                        let mode = PowerSetting.read()
                        if case .lowPower = mode { return (mode, nil as Double?, nil as LimitPair?, Supply.read(),SleepPolicy.read()) }
                        return (mode, measurePackagePowerW(), LimitPair.capture(), Supply.read(),SleepPolicy.read())

                    }.value
                    if !Task.isCancelled && !session.busy && generation == _generation.wrappedValue {
                        policies=profiles
                        if _current.wrappedValue != setting {
                            _target.wrappedValue = setting
                            _current.wrappedValue = setting
                            _message.wrappedValue = ""
                        }
                        pair = limits
                        supply = source
                        session.reconcile(limits)
                        _live.wrappedValue = power
                    }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
    }
}
#endif
