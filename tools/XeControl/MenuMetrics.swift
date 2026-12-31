import SwiftUI

// The right edge is now, even during warm-up. Never stretch a partial
// window or connect across missing samples or a suspended sampler.
struct MenuSeries {
    struct Point {
        let secondsAgo: TimeInterval
        let value: Double
    }
    private(set) var segments: [[Point]] = []
    private(set) var latest: Double?
    private(set) var peak: Double?

    init(_ samples: some Sequence<Reading>, now: Date, key: KeyPath<Reading, Double?>) {
        var previous: Reading?
        for sample in samples {
            let age = now.timeIntervalSince(sample.time)
            guard (0...60).contains(age), let value = sample[keyPath: key],
                  value.isFinite, value >= 0 else {
                previous = nil
                latest = nil
                continue
            }
            let point = Point(secondsAgo: age, value: value)
            if let previous, (0..<2.5).contains(sample.time.timeIntervalSince(previous.time)),
               (0..<2.5).contains(sample.uptime - previous.uptime) {
                segments[segments.count - 1].append(point)
            } else {
                segments.append([point])
            }
            previous = sample
            latest = value
            peak = max(peak ?? value, value)
        }
    }
}

struct MenuMetricGrid {
    static let width: CGFloat = 346
    static let inset: CGFloat = 14
    static let spacing: CGFloat = 9
    static let divider: CGFloat = 1

    static func cellWidth(columns: Int) -> CGFloat {
        let gaps = CGFloat(columns - 1) * (2 * spacing + divider)
        return (width - 2 * inset - gaps) / CGFloat(columns)
    }

    static func rows(_ selection: String) -> [[String]] {
        let keys = selection.split(separator: ",").map(String.init).filter { $0 != "icon" }
        let columns = keys.count == 4 ? 2 : 3
        return stride(from: 0, to: keys.count, by: columns).map {
            Array(keys.dropFirst($0).prefix(columns))
        }
    }

    static func rate(_ value: Double?, compact: Bool) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        let units = ["K", "M", "G", "T", "P", "E"]
        var speed = value * 1000
        var index = 0
        while speed >= 999.5 && index < units.count - 1 {
            speed /= 1000
            index += 1
        }
        let digits = speed < 9.95 ? 1 : 0
        let number = speed > 0 && speed < 0.05 ? "<0.1" : String(format: "%.*f", digits, speed)
        return number + (compact ? units[index] : " " + units[index] + "B/s")
    }
}

private struct MenuPlot: View {
    let series: MenuSeries
    let upload: MenuSeries?
    let color: Color
    let ceiling: Double

    var body: some View {
        Canvas { context, size in
            let bottom = size.height - 4
            let width = size.width - 8
            var guides = Path()
            for y in [4, size.height / 2, bottom] {
                guides.move(to: CGPoint(x: 4, y: y))
                guides.addLine(to: CGPoint(x: width + 4, y: y))
            }
            guides.move(to: CGPoint(x: size.width / 2, y: 4))
            guides.addLine(to: CGPoint(x: size.width / 2, y: bottom))
            context.stroke(guides, with: .color(.secondary.opacity(0.24)),
                           style: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))

            func draw(_ channel: MenuSeries, tint: Color, dashed: Bool) {
                var line = Path()
                var area = Path()
                var endpoint: CGPoint?
                for segment in channel.segments {
                    let points = segment.map { point in
                        CGPoint(x: 4 + width * (1 - point.secondsAgo / 60),
                                y: bottom - (bottom - 4) * (point.value / ceiling))
                    }
                    guard let first = points.first, let last = points.last else { continue }
                    endpoint = last
                    if points.count == 1 {
                        context.fill(Path(ellipseIn: CGRect(x: first.x - 1, y: first.y - 1,
                                                          width: 2, height: 2)), with: .color(tint))
                        continue
                    }
                    line.addLines(points)
                    area.move(to: CGPoint(x: first.x, y: bottom))
                    for point in points { area.addLine(to: point) }
                    area.addLine(to: CGPoint(x: last.x, y: bottom))
                    area.closeSubpath()
                }
                if !dashed {
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [tint.opacity(0.32), tint.opacity(0.035)]),
                        startPoint: CGPoint(x: 0, y: 4), endPoint: CGPoint(x: 0, y: bottom)))
                }
                context.stroke(line, with: .color(tint),
                               style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round,
                                                  dash: dashed ? [4, 3] : []))
                if channel.latest != nil, let endpoint {
                    let dot = Path(ellipseIn: CGRect(x: endpoint.x - 3, y: endpoint.y - 3,
                                                     width: 6, height: 6))
                    context.fill(dot, with: .color(tint))
                    context.stroke(dot, with: .color(.white.opacity(0.9)), lineWidth: 1)
                }
            }
            draw(series, tint: color, dashed: false)
            if let upload { draw(upload, tint: .orange, dashed: true) }
        }
        .frame(height: 25)
        .accessibilityHidden(true)
    }
}

struct MenuMetrics: View {
    @ObservedObject var history: TrendHistory
    let selection: String
    let openPerformance: () -> Void
    @AppStorage("interfaceLanguage") private var lang = Lang.systemDefault
    @State private var tick = Date()

    private func number(_ value: Double?, digits: Int = 1) -> String {
        guard let value else { return "—" }
        if value > 0 && value < 0.01 && digits == 2 { return "<0.01" }
        return String(format: "%.*f", digits, value)
    }

    private func rate(_ value: Double?, down: Bool, compact: Bool) -> some View {
        let title = down ? lang.t("下载", "Download") : lang.t("上传", "Upload")
        let speed = MenuMetricGrid.rate(value, compact: compact)
        return HStack(alignment: .firstTextBaseline, spacing: 1) {
            Image(systemName: down ? "arrow.down" : "arrow.up")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(down ? Color.blue : Color.orange)
            Text(speed).font(.system(size: compact ? 12 : 14, weight: .semibold, design: .rounded))
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value == nil ? lang.t("暂无读数", "No data")
                            : MenuMetricGrid.rate(value, compact: false))
    }

    private func row(_ key: String, title: String, color: Color, unit: String,
                     series: MenuSeries, upload: MenuSeries? = nil, total: Double? = nil, compact: Bool = false) -> some View {
        let capacity = total.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let peak = max(series.peak ?? 0, upload?.peak ?? 0)
        let top: Double = switch key {
        case "gpu" where peak < 10: max(2,ceil(peak))
        case "cpu", "gpu", "watts", "temp": max(10, ceil(peak / 10) * 10)
        case "net": max(0.1, ceil(peak * 10) / 10)
        default: max(1, peak, capacity ?? 0)
        }
        let digits = key == "temp" ? 0 : 1
        let value = number(series.latest, digits: digits)
        let suffix = capacity.map { "/ " + number($0) + " " + unit } ?? unit
        let spoken = series.latest == nil ? lang.t("暂无读数", "No data") : value + " " + unit
        let detail = capacity.map { lang.t("，总计 ", ", Total ") + number($0) + " GiB" } ?? ""
        let plot = MenuPlot(series: series, upload: upload, color: color, ceiling: top)
            .opacity(series.peak == nil && upload?.peak == nil ? 0 : 1)
            .help(lang.t("近 60 秒 · 纵轴上限 ", "Last 60 seconds · Scale maximum ") +
                  number(top, digits: 2) + " " + unit)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .frame(height: 15)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let upload {
                    // Reserve the same baseline as the 17-point readings.
                    Text("0").font(.system(size: 17, weight: .semibold, design: .rounded))
                        .hidden().frame(width: 0).padding(.trailing, -3)
                    rate(series.latest, down: true, compact: compact)
                    rate(upload.latest, down: false, compact: compact)
                } else {
                    Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
                    if series.latest != nil || capacity != nil {
                        Text(suffix).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 22, alignment: .bottomLeading)
            plot
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: upload == nil ? .ignore : .contain)
        .accessibilityLabel(title)
        .accessibilityValue(upload == nil ? spoken + detail : "")
    }

    @ViewBuilder private func metric(_ key: String, samples: ArraySlice<Reading>, now: Date, compact: Bool) -> some View {
        switch key {
        case "cpu":
            row(key, title: "CPU", color: .blue, unit: "%", series: MenuSeries(samples, now: now, key: \.cpu))
        case "gpu":
            row(key, title: GPUActivity.title(lang), color: .purple, unit: "%", series: MenuSeries(samples, now: now, key: \.gpuUsage))
        case "memory":
            row(key, title: lang.t("内存", "RAM"), color: .teal, unit: "GiB",
                series: MenuSeries(samples, now: now, key: \.ramUsedGiB), total: samples.last?.ramTotalGiB)
        case "net":
            row(key, title: lang.t("网速", "Network"), color: .blue, unit: "MB/s",
                series: MenuSeries(samples, now: now, key: \.downMBps),
                upload: MenuSeries(samples, now: now, key: \.upMBps), compact: compact)
        case "watts":
            row(key, title: lang.t("封装功耗", "Package power"), color: .orange, unit: "W",
                series: MenuSeries(samples, now: now, key: \.watts))
        case "temp":
            row(key, title: lang.t("温度", "Temperature"), color: .red, unit: "°C",
                series: MenuSeries(samples, now: now, key: \.temperature))
        default: EmptyView()
        }
    }

    var body: some View {
        let now = max(tick, Date())
        let rows = MenuMetricGrid.rows(selection)
        let live = !history.paused && history.samples.last?.current(at: now) == true
        let samples = live ? history.samples.drop(while: { now.timeIntervalSince($0.time) > 60 }) : []
        let status = history.paused ? lang.t("已暂停", "Paused")
            : live ? lang.t("实时", "Live")
            : history.samples.isEmpty ? lang.t("等待采样", "Waiting") : lang.t("已过期", "Stale")
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action:openPerformance) {
                    HStack(spacing:4) {
                        Text(lang.t("系统性能", "System performance")).font(.system(size:13,weight:.semibold))
                        Image(systemName:"arrow.up.right").font(.system(size:10,weight:.semibold))
                    }.foregroundStyle(.primary)
                }.buttonStyle(.plain).help(lang.t("打开性能与电源","Open Performance & Power"))
                Spacer()
                Text(lang.t("近 60 秒", "Last 60 seconds"))
                Circle().fill(live ? Color.green : Color.secondary).frame(width: 6, height: 6)
                Text(status)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .frame(height: 28)
            ForEach(rows, id: \.self) { keys in
                HStack(spacing: MenuMetricGrid.spacing) {
                    ForEach(keys, id: \.self) { key in
                        if key != keys.first {
                            Divider().frame(width: MenuMetricGrid.divider, height: 55)
                        }
                        metric(key, samples: samples, now: now, compact: keys.count == 3)
                            .frame(width: MenuMetricGrid.cellWidth(columns: keys.count))
                    }
                }.padding(.vertical, 5)
            }
        }
        .padding(.horizontal, MenuMetricGrid.inset).padding(.vertical, 4)
        .frame(width: MenuMetricGrid.width)
        // Published samples already redraw the graph. Invalidate once if they stop.
        .task(id: live ? history.samples.last?.time : nil) {
            guard live, let time = history.samples.last?.time else { return }
            let remaining = time.addingTimeInterval(3).timeIntervalSinceNow
            guard remaining > 0 else { return }
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            guard !Task.isCancelled else { return }
            tick = Date()
        }
    }
}
