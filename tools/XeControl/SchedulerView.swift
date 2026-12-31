import SwiftUI

/// A paired, in-process sample. Never persist counters across boot or driver resets.
struct SchedulerReading: Sendable {
    let tick: UInt64
    let policy: Scheduling
    let energy: UInt64?

    static func capture() -> Self {
        let policy = Scheduling.capture()
        let energy = UInt64(sys("debug.xe_pkg_energy_uj"))
        return Self(tick: DispatchTime.now().uptimeNanoseconds, policy: policy, energy: energy)
    }
}

struct SchedulerWindow: Sendable {
    let seconds: Double
    let performance, efficiency, fallback: UInt64
    let joules: Double?
    var watts: Double? { joules.map { $0 / seconds } }

    init?(_ first: SchedulerReading, _ last: SchedulerReading) {
        let a = first.policy, b = last.policy
        guard a.active, b.active, a.p == b.p, a.e == b.e,
              last.tick > first.tick, last.tick - first.tick <= 5_000_000_000,
              let p = a.selectedP, let pp = b.selectedP, pp >= p,
              let e = a.selectedE, let ee = b.selectedE, ee >= e,
              let n = a.native, let nn = b.native, nn >= n else { return nil }
        seconds = Double(last.tick - first.tick) / 1e9
        performance = pp - p
        efficiency = ee - e
        fallback = nn - n
        if let x = first.energy, let y = last.energy, y > x {
            joules = Double(y - x) / 1e6
        } else {
            // The driver exports scaled 32-bit RAPL ticks without a wrap epoch.
            joules = nil
        }
    }
}

struct SchedulerCard: View {
    let lang: Lang
    @State private var running = false
    @State private var unavailable = false
    @State private var window: SchedulerWindow?
    @State private var sampledAt = Date()

    var body: some View {
        let t = lang.t
        Card(title: t("调度变化", "Scheduler activity"),
             subtitle: t("手动读取全系统两秒增量，不启动测试任务。", "Read system-wide changes over two seconds without starting a workload."),
             icon: "waveform.path.ecg", tint: .teal) {
            HStack(spacing: 10) {
                Button {
                    running.toggle()
                    unavailable = false
                } label: {
                    Label(running ? t("取消", "Cancel") : t("采样两秒", "Sample for 2 s"),
                          systemImage: running ? "stop.circle" : "timer")
                }
                if running {
                    ProgressView().controlSize(.small)
                    Text(t("正在读取计数器", "Reading counters")).foregroundStyle(.secondary)
                } else if let window, !unavailable {
                    Text(sampledAt, style: .time)
                    Text(String(format: "%.2f s", window.seconds))
                }
            }.font(.callout).monospacedDigit()
            if !running {
                if unavailable {
                    Text(t("未取得连续的 HFI 计数。请确认驱动已启用，或在唤醒后重新采样。",
                           "No continuous HFI counters. Check driver status or sample again after wake."))
                        .foregroundStyle(.secondary)
                } else if let window {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 5) {
                        GridRow {
                            Text(t("性能优先", "Performance"))
                            Text(t("能效优先", "Efficiency"))
                            Text(t("系统回退", "Native fallback"))
                        }.font(.caption).foregroundStyle(.secondary)
                        GridRow {
                            Text("+\(window.performance)").foregroundStyle(.blue)
                            Text("+\(window.efficiency)").foregroundStyle(.teal)
                            Text("+\(window.fallback)")
                        }.font(.headline).monospacedDigit()
                    }
                    if let watts = window.watts, let joules = window.joules {
                        LabeledContent(t("同期整包均值与能耗", "Package average and energy"),
                                       value: String(format: "%.1f W · %.2f J", watts, joules)).monospacedDigit()
                    } else {
                        Text(t("同期整包能耗不可用，可能缺少计数或已回绕。", "Package energy unavailable. The counter may be missing or have wrapped."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(t("回退表示由系统选核，例如优先级不在策略范围或没有空闲候选。次数不代表驻留时间，也不能归因于某个应用。",
                   "Fallback means macOS chose the CPU, for example outside policy priorities or without an idle candidate. Counts measure neither residency nor activity of a specific app."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: running) {
            guard running else { return }
            let first = await Task.detached(priority: .utility) { SchedulerReading.capture() }.value
            guard !Task.isCancelled else { return }
            if first.policy.active && first.policy.selectedP != nil {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                let last = await Task.detached(priority: .utility) { SchedulerReading.capture() }.value
                guard !Task.isCancelled else { return }
                window = SchedulerWindow(first, last)
                sampledAt = Date()
            } else {
                window = nil
            }
            unavailable = window == nil
            running = false
        }
        .onDisappear { running = false }
    }
}
