import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor final class EFISelection: ObservableObject {
    @Published var source: URL? { didSet { invalidateDrill() } }
    private(set) var generation = UUID()
    @Published var verifiedBackup = false
    func invalidateDrill() {
        generation = UUID()
        verifiedBackup = false
    }
    @Published var reference: URL?
    static let localKernel: String? = {
        guard XeHost.current.isIntel else { return nil }
        let version = sys("kern.osrelease")
        return MacFieldEvidence.supportedKernel(version) ? version : nil
    }()
    static func kernel(_ fallback: String) -> String {
        guard let version = localKernel, version.prefix(3) == fallback.prefix(3) else { return fallback }
        return version
    }
    @Published var target = EFISelection.localKernel ?? "25.6.0" { didSet { generation = UUID() } }
}

/// Read-only. Source URLs stay transient and never appear in the copied report.
struct EFIManagerView: View {
    let lang: Lang

    private struct Request: Equatable {
        let source: URL?
        let reference: URL?
        let target: String
        let language: Lang
        let revision: Int
    }

    @ObservedObject var selection: EFISelection
    @ObservedObject var manager: MaintenanceStore
    let checking: Bool
    @ObservedObject var power: PowerSession
    @ObservedObject var history: TrendHistory
    private var locked:Bool { checking || power.busy || history.start != nil }
    private let confirming = State(initialValue: false)
    private let confirmation = State<UUID?>(initialValue: nil)
    private let revision = State(initialValue: 0)
    private let report = State<EFIInspection?>(initialValue: nil)
    private let completed = State<Request?>(initialValue: nil)
    private let copied = State(initialValue: false)
    private let hover = State(initialValue: false)
    private let issuesOnly = State(initialValue: false)

    private var request: Request {
        Request(source: selection.source, reference: selection.reference,
                target: selection.target, language: lang, revision: revision.wrappedValue)
    }

    private func select(_ url: URL?, asReference: Bool) {
        if asReference { selection.reference = url }
        else {
            selection.source = url
            if url == nil { selection.reference = nil }
        }
        revision.wrappedValue += 1
    }

    private func choose(asReference: Bool) {
        let panel = NSOpenPanel()
        panel.title = asReference ? lang.t("选择对照配置", "Choose reference") : lang.t("选择 EFI 副本或 config.plist", "Choose an EFI copy or config.plist")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .propertyList]
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        if panel.runModal() == .OK, let url = panel.url { select(url, asReference: asReference) }
    }

    private func run(_ input: Request) async {
        copied.wrappedValue = false
        issuesOnly.wrappedValue = false
        report.wrappedValue = nil
        completed.wrappedValue = nil
        guard let url = input.source else { return }
        let compareLocal = input.target == EFISelection.localKernel
        let job = Task.detached(priority: .userInitiated) { () -> EFIInspection? in
            guard var result = try? EFIInspector.inspect(url, against: input.reference, target: input.target, lang: input.language) else { return nil }
            if compareLocal && !Task.isCancelled {
                let registry = runTool("/usr/bin/kmutil", ["showloaded","--list-only"], requireSuccess: true)
                result.compareRuntime(MacFieldEvidence.drivers(registry), lang:input.language)
            }
            return result
        }
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: {
            job.cancel()
        }
        guard !Task.isCancelled && request == input else { return }
        issuesOnly.wrappedValue = (result?.issues ?? 0) + (result?.pending ?? 0) > 0
        report.wrappedValue = result
        completed.wrappedValue = input
        selection.verifiedBackup = result?.checks.contains(where:{ $0.title == "SHA-256" && $0.level == .ok }) == true
    }

    private var choices: some View {
        let t = lang.t
        return Card(title: t("检查 EFI 副本或 config.plist", "Inspect an EFI copy or config.plist"),
                    subtitle: t("只读检查。选择文件或更改目标系统后自动刷新。可添加另一份配置作对照。", "Read only. Results refresh when you choose a file or change the target. You can add a reference configuration."),
                    icon: "externaldrive.badge.checkmark", tint: .indigo) {
            HStack(spacing: 10) {
                Picker(t("目标系统", "Target"), selection: $selection.target) {
                    Text("macOS 26 Tahoe").tag(EFISelection.kernel("25.6.0"))
                    Text("macOS 15 Sequoia").tag(EFISelection.kernel("24.6.0"))
                    Text("macOS 14 Sonoma").tag(EFISelection.kernel("23.6.0"))
                }.pickerStyle(.menu).fixedSize()
                Spacer(minLength: 8)
                Text("Darwin \(selection.target)")
                    .font(.caption).foregroundStyle(.secondary)
                    .help(t("OpenCore 用 Darwin 内核号（25=macOS 26 Tahoe，24=Sequoia，23=Sonoma）判断驱动适用范围",
                            "OpenCore matches kext MinKernel/MaxKernel using Darwin kernel versions (25=Tahoe, 24=Sequoia, 23=Sonoma)"))
            }
            Button { choose(asReference: false) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selection.source == nil ? t("选择或拖入 EFI、OC、备份目录或 config.plist", "Choose or drop an EFI, OC or backup folder, or config.plist") :
                            t("更换检查对象", "Choose another input")).fontWeight(.medium)
                        Text(selection.source?.lastPathComponent ?? t("目录可核对依赖文件，单个 plist 只检查配置。", "Folders allow file checks. A single plist checks settings only."))
                            .lineLimit(1).truncationMode(.middle)
                            .font(.caption).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.padding(14).contentShape(Rectangle())
                    .background(XeUI.brand.opacity(hover.wrappedValue ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: XeUI.innerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: XeUI.innerRadius, style: .continuous).strokeBorder(XeUI.brand.opacity(hover.wrappedValue ? 0.85 : 0.42),
                             style: StrokeStyle(lineWidth: 1, dash: [5])))
            }
            .buttonStyle(.plain)
            .dropDestination(for: URL.self) { urls, _ in
                guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                select(url, asReference: false)
                return true
            } isTargeted: { hover.wrappedValue = $0 }
            if selection.source != nil {
                HStack {
                    Button(selection.reference == nil ? t("添加对照…", "Add reference…") : t("更换对照…", "Replace reference…")) {
                        choose(asReference: true)
                    }
                    if let reference = selection.reference {
                        Text(reference.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button(t("移除对照", "Remove reference")) { select(nil, asReference: true) }
                    }
                    Spacer()
                    Button(t("重新检查", "Recheck")) {
                        selection.invalidateDrill()
                        revision.wrappedValue += 1
                    }
                    Button(t("清空", "Clear")) { select(nil, asReference: false) }
                }
            }
        }
    }

    private func rows(_ entries: [EFIInspection.Finding]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.offset) { i, entry in
                if i > 0 { Divider() }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: entry.level == .stop ? "xmark.octagon.fill" :
                        entry.level == .review ? "exclamationmark.triangle.fill" :
                        entry.level == .ok ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(entry.level == .stop ? Color.red : entry.level == .review ? .orange :
                                            entry.level == .ok ? .green : .secondary)
                        .accessibilityLabel(entry.level.title(lang))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment:.firstTextBaseline) {
                            Text(entry.title).fontWeight(.medium)
                            if entry.level == .stop || entry.level == .review {
                                Text(entry.level.title(lang)).font(.caption.weight(.medium))
                                    .padding(.horizontal,7).padding(.vertical,2)
                                    .background((entry.level == .stop ? Color.red : Color.orange).opacity(0.12),in:Capsule())
                                    .fixedSize().accessibilityHidden(true)
                            }
                        }
                        Text(entry.detail).textSelection(.enabled).foregroundStyle(.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.vertical, 8)
            }
            if entries.isEmpty {
                Text(lang.t("没有需要处理的检查项。", "No findings need review.")).foregroundStyle(.secondary)
            }
        }
    }

    private func outcome(_ result: EFIInspection) -> some View {
        let t = lang.t
        let n = result.issues, p = result.pending
        return VStack(alignment: .leading, spacing: 14) {
            Card(title: result.scope + " · " + t("\(n) 项需修复，\(p) 项待核实", "\(n) to fix, \(p) to review"),
                 subtitle: t("检查结果不代表能够启动。列表序号从 1 开始。", "Bootability is untested. Entry numbers start at 1."),
                 icon: "list.bullet.clipboard", tint: n > 0 ? .red : .indigo) {
                HStack {
                    Text("Kext \(result.kexts)    ACPI \(result.tables)    UEFI \(result.drivers)").monospacedDigit()
                    Spacer()
                    Toggle(t("只看问题", "Issues only"), isOn: issuesOnly.projectedValue)
                        .toggleStyle(.switch).controlSize(.small)
                }
                rows(result.checks.filter { !issuesOnly.wrappedValue || $0.level == .stop || $0.level == .review }
                    .sorted { $0.level.rawValue < $1.level.rawValue })
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        copyToClipboard(result.summary(lang))
                        copied.wrappedValue = true
                    } label: {
                        Label(copied.wrappedValue ? t("已复制", "Copied") : t("复制脱敏摘要", "Copy summary"),
                              systemImage: copied.wrappedValue ? "checkmark" : "doc.on.doc")
                    }
                    Text(t("摘要不包含个人标识、路径或原始配置。", "The summary omits identifiers, paths and raw configuration."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !result.comparison.isEmpty {
                Card(title: t("配置差异 · 对照 → 检查对象", "Config changes · reference → inspected"),
                     subtitle: t("仅对比配置，隐藏身份字段、路径和自定义参数。未对比驱动文件。", "Settings only. Identity values, paths and custom arguments are hidden. Driver files are not compared."),
                     icon: "arrow.left.arrow.right", tint: .purple) {
                    rows(result.comparison)
                }
            }
        }
    }

    private func backupCheck(_ input: Request) -> some View {
        let t = lang.t
        let ready = completed.wrappedValue == input && selection.verifiedBackup
        return Card(title: t("验证 EFI 备份能否完整复制", "Verify an EFI backup by copying it"),
                    icon: "externaldrive.badge.checkmark", tint: .teal) {
            Text(t("点「验证临时副本」后，应用会在临时目录复制文件，逐个核对 SHA-256 并清理副本。不会改动原件和启动分区，也无法确认能否启动。",
                   "Verify temporary copy rebuilds the backup locally, checks every file hash and removes the copy. The original and boot partition stay untouched. Bootability is not tested."))
                .foregroundStyle(.secondary)
            if manager.job != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Button(t("取消验证", "Cancel verification")) { manager.job?.cancel() }
                }
            } else if ready {
                Button(t("验证临时副本…", "Verify temporary copy…")) {
                    confirmation.wrappedValue = selection.generation
                    confirming.wrappedValue = true
                }.disabled(locked)
                if locked {
                    Text(t("请先结束记录，等待体检或电源操作完成。", "Stop recording and wait for any checkup or power change to finish."))
                        .foregroundStyle(.secondary)
                }
            }
            if manager.cleanupFailed {
                Text(t("有临时副本清理失败，请检查本机临时目录中的 XeDrill 文件夹。","Cleanup failed. Check the XeDrill folder in local temporary storage.")).foregroundStyle(.red)
            }
            if let error = manager.drillMessage, manager.matches(selection,lang) { Text(error).foregroundStyle(.orange) }
            if manager.job == nil, manager.drillDate != nil, !manager.matches(selection,lang) {
                Text(t("所选备份、目标或语言已变化，请重新验证。","Selection, system or language changed. Verify again.")).foregroundStyle(.secondary)
            }
            if manager.job == nil, let date = manager.drillDate, manager.matches(selection,lang), let result = manager.drill {
                Text(t("上次验证 · ","Last verification · ") + date.formatted()).font(.caption).foregroundStyle(.secondary)
                let check = result.inspection
                let bytes = ByteCountFormatter.string(fromByteCount:Int64(result.bytes),countStyle:.file)
                Text("Darwin \(check.target) · \(result.count) " + t("个文件已复核","files verified") + " · \(bytes) · " + t("临时副本已清理","Copy removed"))
                Label(t("\(check.issues) 项需修复，\(check.pending) 项待核实","\(check.issues) to fix, \(check.pending) to review"),systemImage:"list.bullet.clipboard")
                    .foregroundStyle(check.issues > 0 || check.pending > 0 ? Color.orange : Color.secondary)
                rows(check.checks)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog(t("验证临时副本？", "Verify temporary copy?"),
                            isPresented: confirming.projectedValue,
                            titleVisibility: .visible) {
            Button(t("开始验证", "Start verification")) {
                guard confirmation.wrappedValue == selection.generation, !locked, selection.verifiedBackup,
                      completed.wrappedValue == request else { return }
                manager.rehearse(selection, lang)
            }
        } message: {
            Text((selection.source?.lastPathComponent ?? "") + " · Darwin " + selection.target)
        }
    }

    private func guide(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:icon).frame(width:26,height:26).foregroundStyle(XeUI.brand)
                .background(XeUI.brand.opacity(0.09),in:RoundedRectangle(cornerRadius:7))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.accessibilityElement(children:.combine)
    }

    var body: some View {
        let t = lang.t
        let input = request
        XePage {
            choices
            if input.source == nil {
                Card(title: t("更新前检查", "Before an update"), icon: "checklist", tint: .indigo) {
                    guide("folder",t("检查引导文件","Check boot files"),
                          t("选择完整 EFI 副本，核对驱动和 ACPI 表。单个 config.plist 仅检查配置。","Choose an EFI copy to inspect drivers and ACPI tables. A config.plist alone checks settings only."))
                    Divider()
                    guide("arrow.left.arrow.right",t("对比原版配置","Compare configurations"),
                          t("点“添加对照”选择原版配置，查看改动和机型身份是否一致。","Use Add reference to review changes and check whether the model identity matches."))
                    Divider()
                    guide("externaldrive.badge.checkmark",t("验证其他电脑的备份","Verify another computer’s backup"),
                          t("选择包含 EFI 文件夹和 manifest.json 的外层目录。清单通过后可验证临时副本。","Choose the folder containing EFI and manifest.json. A valid manifest enables temporary copy verification."))
                }.fixedSize(horizontal: false, vertical: true)
            } else if completed.wrappedValue != input {
                ProgressView(t("正在核对文件…", "Checking files…")).controlSize(.small)
            } else if let result = report.wrappedValue {
                outcome(result)
            } else {
                Label(t("无法读取 OpenCore 配置。请检查文件权限，或重新选择 EFI 副本或 config.plist。", "Cannot read OpenCore settings. Check access or choose another EFI copy or config.plist."),
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if selection.verifiedBackup || manager.job != nil || manager.cleanupFailed {
                backupCheck(input)
            }
        }.task(id: input) { await run(input) }
    }
}
