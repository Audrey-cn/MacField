import SwiftUI
import AppKit
import IOKit
import UniformTypeIdentifiers

struct BenchClip {
    let url: URL
    let codec: String

    static func inspect(_ url: URL) -> Self? {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 32) else { return nil }
        switch url.pathExtension.lowercased() {
        case "ivf":
            guard bytes.count == 32, bytes.starts(with: [68, 75, 73, 70, 0, 0]),
                  Int(bytes[6]) + 256 * Int(bytes[7]) >= 32 else { return nil }
            switch String(decoding: bytes[8..<12], as: UTF8.self) {
            case "AV01": return Self(url: url, codec: "AV1")
            case "VP90": return Self(url: url, codec: "VP9")
            default: return nil
            }
        case "hevc":
            guard bytes.count >= 6, bytes.starts(with: [0, 0, 1]) || bytes.starts(with: [0, 0, 0, 1]) else { return nil }
            return Self(url: url, codec: "HEVC")
        default: return nil
        }
    }

    // Accept only the summary emitted by the selected tool after successful exit.
    static func metrics(_ text: String, codec: String, encode: Bool) -> (Int, Double)? {
        let prefix = encode ? "VDBOX HW " : "\(codec): "
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix(prefix) && $0.hasSuffix(" FPS") }) else { return nil }
        let items = line.dropFirst(prefix.count).split(separator: " ")
        guard items.count >= 4, items[1] == (encode ? "frames" : "frames,"),
              let count = Int(items[0]), count > 0,
              let fps = Double(items[items.count - 2]), fps.isFinite, fps > 0 else { return nil }
        return (count, fps)
    }
}

// One reading per existing background poll, plus a fresh one at launch.
// Helper and hardware lookups must not run during view updates.
struct BenchSnapshot: Sendable {
    let media: MediaReportScan
    let firmware: Bool?
    let supported: Bool
    let helpers: URL?

    static func capture() -> Self {
        let root = Bundle.main.bundleURL
        let helpers = CapabilityFacts.hasHelpers(in:root) ? root.appendingPathComponent("Contents/Helpers") : nil
        let supported: Bool
        if #available(macOS 15, *) { supported = hasTGLDriver() } else { supported = false }
        let firmware = SiliconSnapshot.firmwareReady()
        return Self(media:.capture(), firmware:firmware, supported:supported, helpers:helpers)
    }

    func gate(linked:Bool, timedOut:Bool) -> MediaGate {
        MediaGate.evaluate(supported:supported, scanned:true, timedOut:timedOut,
                           resets:media.history, firmware:firmware, helpers:linked && helpers != nil)
    }
}

@MainActor final class BenchActivity: ObservableObject {
    @Published private(set) var running = false
    private var process: Process?
    private(set) var stopping = false

    func started(_ process: Process) {
        self.process = process
        stopping = false
        running = true
    }

    func stop() {
        guard let process, !stopping else { return }
        stopping = true
        if process.isRunning { process.terminate() }
    }

    func finished() {
        process = nil
        running = false
    }
}

struct BenchTab: View {
    let lang: Lang
    private enum Phase { case idle, running, stopping, cancelled, failed, unverified, completed }
    private let audit = State<MediaAudit?>(initialValue: nil)
    private let reading = State<BenchSnapshot?>(initialValue:nil)
    @Binding var lastTimeout: Bool
    @ObservedObject var activity: BenchActivity

    init(lang: Lang, lastTimeout: Binding<Bool>, activity: BenchActivity = BenchActivity()) {
        self.lang = lang
        _lastTimeout = lastTimeout
        self.activity = activity
    }
    private var gate: MediaGate {
        guard let scan = reading.wrappedValue, let report = audit.wrappedValue else { return .scanning }
        return scan.gate(linked:report.appLink == .linkedOnDisk, timedOut:lastTimeout)
    }
    private let _phase = State(initialValue: Phase.idle)
    private let _clip = State<BenchClip?>(initialValue: nil)
    private let _output = State(initialValue: "")
    private let _headline = State(initialValue: "")
    private var phase: Phase { _phase.wrappedValue }
    private var busy: Bool { phase == .running || phase == .stopping }
    private var clip: BenchClip? { _clip.wrappedValue }

    private func show(_ state: Phase, _ message: String) {
        _phase.wrappedValue = state
        _headline.wrappedValue = message
    }

    private func select(_ url: URL) {
        guard !busy else { return }
        _output.wrappedValue = ""
        _clip.wrappedValue = BenchClip.inspect(url)
        if clip == nil {
            show(.failed, lang.t("无法识别文件。请选择 AV01 / VP90 的 IVF 或 Annex-B .hevc。",
                                 "Choose an IVF with AV01 or VP90 FourCC, or an Annex-B .hevc file."))
        } else { show(.idle, "") }
    }

    private func stop() {
        guard phase == .running else { return }
        show(.stopping, lang.t("正在停止…", "Stopping…"))
        activity.stop()
    }

    private func run(_ url: URL, clip: BenchClip?, expected: Int? = nil) {
        guard !busy, !activity.running, gate == .ready else { return }
        _output.wrappedValue = ""
        let encode = clip == nil
        let codec = clip?.codec ?? "HEVC"
        let args: [String]
        if let clip {
            guard BenchClip.inspect(clip.url)?.codec == codec else {
                select(clip.url)
                show(.failed, lang.t("文件已变化，请重新选择。", "File changed. Choose it again."))
                return
            }
            args = ["--benchmark", clip.url.path]
        } else {
            args = ["--10bit", "--1080p", "--gop", "8", "--no-output"]
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = url
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = pipe
        // Use fresh values immediately before launch, independent of SwiftUI state propagation.
        let linked = MediaAudit.helperLink(in: Bundle.main.bundleURL) == .linkedOnDisk
        let scan = BenchSnapshot.capture()
        reading.wrappedValue = scan
        let preflight = scan.gate(linked:linked, timedOut:lastTimeout)
        guard preflight == .ready else {
            show(.failed, scan.media.notice(preflight,lang))
            return
        }
        guard !GPUHistory.hasHold() else {
            show(.failed, GPUHistory.holdAdvice(lang))
            return
        }
        do { try process.run() }
        catch { show(.failed, error.localizedDescription); return }
        activity.started(process)
        show(.running, lang.t("正在测试 \(codec)…", "Measuring \(codec)…"))
        Task {
            let (code, log) = await Task.detached {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data.suffix(32768), as: UTF8.self))
            }.value
            _output.wrappedValue = log
            defer { activity.finished() }
            let after = await Task.detached(priority:.utility) { BenchSnapshot.capture() }.value
            reading.wrappedValue = after
            let finalGate = after.gate(linked:linked,timedOut:lastTimeout)
            if log.contains("VCS0") && log.localizedCaseInsensitiveContains("timeout") {
                lastTimeout = true
                show(.failed,lang.t("视频引擎响应超时。请停止测试，在本机概览运行体检。","Video engine timeout. Stop testing and run a checkup in Overview."))
            } else if activity.stopping {
                show(.cancelled, lang.t("已取消，本次结果不计。", "Cancelled. Result discarded."))
            } else if finalGate != .ready {
                show(.unverified, after.media.notice(finalGate,lang))
            } else if code != 0 {
                show(.failed, lang.t("测试失败，退出码 \(code)。请查看下方日志。", "Failed with exit code \(code). See log below."))
            } else if let (count, fps) = BenchClip.metrics(log, codec: codec, encode: encode) {
                if let expected, count != expected {
                    show(.unverified, lang.t("收到 \(count) 帧，预期 \(expected) 帧。请检查日志。",
                                             "Received \(count) of \(expected) expected frames. Check the log."))
                    return
                }
                let speed = String(format: "%.2f FPS", fps)
                show(.completed, lang.t("吞吐测试完成 · \(codec) · \(count) 帧 · \(speed) · 像素未校验",
                                        "Throughput measured · \(codec) · \(count) frames · \(speed) · Pixels unverified"))
            } else {
                show(.unverified, lang.t("未取得有效帧数和帧率，结果不可用。", "No valid frame count and rate. Inconclusive."))
            }
        }
    }

    var body: some View {
        let currentGate = gate
        let compatible = currentGate == .ready && audit.wrappedValue != nil
        let helpers = reading.wrappedValue?.helpers
        let decoder = helpers?.appendingPathComponent("vdbox-y4m", isDirectory:false)
        let encoder = helpers?.appendingPathComponent("vdbox_hevc_encode", isDirectory:false)
        let message = reading.wrappedValue?.media.notice(currentGate,lang) ?? currentGate.notice(lang)
        XePage {
                Card(title: lang.t("媒体吞吐测试", "Media throughput"),
                     subtitle: lang.t("Intel Gen12 VDBOX。解码包含读回，编码统计提交至完成。",
                                      "Intel Gen12 VDBOX. Decode includes readback. Encode measures submission to completion."),
                     icon: "film.stack", tint: .indigo) {
                    if currentGate.testsPaused {
                        VStack(alignment:.leading,spacing:6) {
                            Label(lang.t("视频硬件测试已暂停","Hardware video tests paused"),systemImage:"pause.circle.fill")
                                .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                            Text(lang.t("仅限制这里的编解码测试，不会关闭系统视频播放。","This limits the codec tests here. It does not disable video playback."))
                                .fixedSize(horizontal:false,vertical:true)
                            Text(message).font(.callout).foregroundStyle(.secondary)
                                .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }
                    } else if currentGate != .ready {
                        Label(message, systemImage: "info.circle").foregroundStyle(.orange)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    if phase != .idle {
                        HStack {
                            if busy { ProgressView().controlSize(.small) }
                            Text(_headline.wrappedValue).textSelection(.enabled)
                                .foregroundStyle(phase == .failed ? Color.red : phase == .unverified ? Color.orange : Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if busy {
                                Button(lang.t("停止", "Stop"), role: .destructive) { stop() }.disabled(phase == .stopping)
                            }
                        }
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            HStack {
                                Button(lang.t("选择文件…", "Choose file…")) {
                                    let panel = NSOpenPanel()
                                    panel.allowedContentTypes = [UTType(filenameExtension: "ivf") ?? .data, UTType(filenameExtension: "hevc") ?? .data]
                                    if panel.runModal() == .OK, let url = panel.url { select(url) }
                                }
                                if let clip {
                                    Text("\(clip.codec) · \(clip.url.lastPathComponent)")
                                        .lineLimit(1).truncationMode(.middle).help(clip.url.lastPathComponent)
                                } else {
                                    Text(lang.t("拖入 .ivf 或 .hevc", "Drop an .ivf or .hevc file")).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                            .dropDestination(for: URL.self) { urls, _ in
                                guard !busy, urls.count == 1, let url = urls.first else { return false }
                                select(url)
                                return true
                            }
                            Button(lang.t("测解码吞吐", "Measure decode")) {
                                if let decoder, let clip { run(decoder, clip: clip) }
                            }
                            .disabled(!compatible || decoder == nil || clip == nil)
                            .gridColumnAlignment(.trailing)
                        }
                        Divider()
                        GridRow {
                            Text(lang.t("AV1 解码 · 内置 320 × 240 10 位样片 · 48 帧", "AV1 decode · built-in 320 × 240 10-bit clip · 48 frames"))
                                .fixedSize(horizontal: false, vertical: true)
                            Button(lang.t("测试样片", "Test sample")) {
                                if let decoder, let url = Bundle.main.url(forResource: "test10", withExtension: "ivf"),
                                   let sample = BenchClip.inspect(url), sample.codec == "AV1" {
                                    _clip.wrappedValue = sample
                                    run(decoder, clip: sample, expected: 48)
                                } else { show(.failed,lang.t("找不到内置样片。", "Bundled sample unavailable.")) }
                            }.disabled(!compatible || decoder == nil)
                        }
                        GridRow {
                            Text(lang.t("HEVC 编码 · 内置 1080p 10 位样本 · 8 帧", "HEVC encode · built-in 1080p 10-bit sample · 8 frames"))
                                .fixedSize(horizontal: false, vertical: true)
                            Button(lang.t("测编码吞吐", "Measure encode")) {
                                if let encoder { run(encoder, clip: nil, expected: 8) }
                            }.disabled(!compatible || encoder == nil)
                        }
                    }
                    .disabled(busy)
                    Text(lang.t("仅在内存中运行，不保存视频。", "In memory only. No video is saved."))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !_output.wrappedValue.isEmpty {
                    ReportBox(text: _output.wrappedValue).frame(minHeight: 160)
                }
                PassiveVideoCard(lang:lang)
                if let report = audit.wrappedValue {
                    MediaComparisonCard(lang: lang, audit: report)
                } else {
                    ProgressView(lang.t("正在读取媒体组件…", "Inspecting media components…"))
                }
        }
        .task {
            let report = await Task.detached(priority: .utility) { MediaAudit.capture() }.value
            guard !Task.isCancelled else { return }
            audit.wrappedValue = report
        }
        .task(id: busy) {
            while !Task.isCancelled {
                let current = await Task.detached(priority: .utility) { BenchSnapshot.capture() }.value
                guard !Task.isCancelled else { return }
                reading.wrappedValue = current
                if phase == .running, current.gate(linked:audit.wrappedValue?.appLink == .linkedOnDisk,
                                                   timedOut:lastTimeout) != .ready {
                    stop()
                }
                do { try await Task.sleep(for: .seconds(busy ? 1 : 30)) } catch { return }
            }
        }
        .onDisappear { stop() }
    }
}

private struct MediaComparisonCard: View {
    let lang: Lang
    let audit: MediaAudit

    private func row(_ title: String, _ image: MediaImage, _ link: MediaAudit.Link) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer(minLength: 8)
                Text(audit.linkLabel(link, lang)).font(.caption)
                    .foregroundStyle(link == .missingInterfaces ? Color.orange : Color.secondary)
            }
            Text(image.summary(lang)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        Card(title: lang.t("媒体组件对照", "Media components"),
             subtitle: lang.t("核对磁盘上的组件和接口。",
                              "Check installed files and interfaces."),
             icon: "rectangle.stack", tint: .blue) {
            row(lang.t("系统 VP9", "System VP9"), audit.system, audit.systemLink)
            Divider()
            row("XeControl", audit.app, audit.appLink)
            if audit.comparison == .differentExports, audit.app.codecs.contains("HEVC"),
               !audit.system.codecs.contains("HEVC") {
                Text(lang.t("App 库提供额外的 HEVC 接口。系统 VP9 通路另用一份库，不能据此判断 VP9 故障。",
                            "The app library adds HEVC APIs. The system VP9 path uses a separate copy. This difference alone does not indicate a VP9 fault."))
                    .font(.callout)
            } else {
                Text(audit.comparisonText(lang)).font(.callout)
            }
            DisclosureGroup(lang.t("构建与恢复", "Builds and recovery")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(audit.report(lang)).font(.caption.monospaced()).textSelection(.enabled)
                    Text(lang.t("两处组件分开恢复。请勿用 App 内的库替换系统文件。恢复系统驱动前请先核对原件。",
                                "Recover each component separately. Never copy the app library into the driver. Verify the original before restoring."))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
        }
    }
}

private struct PassiveVideoCard:View {
    let lang:Lang
    @State private var result:VideoObservation?
    @State private var timestamp:Date?
    @State private var running = false
    var body:some View {
        let t = lang.t
        Card(title:t("只读观察视频活动","Observe video activity"),
             subtitle:t("读取系统视频计数，保护继续生效。","Read system video counters with protection in place."),
             icon:"waveform.path",tint:.teal) {
            HStack {
                Button(running ? t("取消","Cancel") : t("观察 6 秒","Observe for 6 s")) {
                    result = nil; timestamp = nil; running.toggle()
                }
                if running { ProgressView().controlSize(.small) }
                if let timestamp { Text(timestamp,style:.time).foregroundStyle(.secondary) }
                Spacer()
                if let peak = result?.peakContexts {
                    Text(t("视频上下文峰值 ","Peak video contexts ") + String(peak)).monospacedDigit()
                }
            }
            if let result {
                Text(result.message(lang)).fixedSize(horizontal:false,vertical:true)
                if let finish = result.finishChange,let swap = result.swapChange {
                    Text(t("驱动原始计数变化","Raw counter changes") + " · Finish +\(finish) · Swap +\(swap) · " + String(result.samples) + t(" 次读数"," samples"))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .task(id:running) {
            guard running else { return }
            let request = Task.detached(priority:.utility) { VideoObservation.measure() }
            let response = await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
            guard !Task.isCancelled && running else { return }
            result = response; timestamp = Date(); running = false
        }
    }
}
