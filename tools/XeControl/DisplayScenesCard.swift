import SwiftUI

@MainActor
struct DisplayScenesCard: View {
    let lang: Lang
    @ObservedObject private var scenes = DisplayScenes.shared
    @XePalette private var scheme: ColorScheme
    @State private var name = ""
    @State private var renaming: UUID?
    @State private var deleting: DisplayScenes.Scene?
    @FocusState private var editing: Bool

    private var locked: Bool { scenes.busy || scenes.pending != nil }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        scenes.items.contains { $0.id != renaming && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
    }

    private func finishEditing() {
        name = ""
        renaming = nil
        editing = false
    }

    private func save() {
        let value = trimmed
        guard !locked, !value.isEmpty, value.count <= 32, !duplicate else { return }
        if let id = renaming {
            scenes.rename(id, to: value, lang: lang)
            if scenes.items.contains(where: { $0.id == id && $0.name == value }) { finishEditing() }
        } else {
            Task {
                await scenes.save(value, lang: lang)
                if scenes.items.contains(where: { $0.name == value }), trimmed == value { finishEditing() }
            }
        }
    }

    private var editor: some View {
        let t = lang.t
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField(t("场景名称，例如「办公桌」", "Scene name, e.g. Desk"), text: $name)
                    .textFieldStyle(.roundedBorder).focused($editing).onSubmit(save)
                    .accessibilityLabel(t("场景名称", "Scene name"))
                    .onChange(of: name) { _, next in
                        if next.count > 32 { name = String(next.prefix(32)) }
                    }
                if renaming != nil {
                    Button(t("取消", "Cancel"), action: finishEditing)
                }
                Button(action: save) {
                    Label(renaming == nil ? t("保存当前场景", "Save current scene") : t("重命名", "Rename"),
                          systemImage: renaming == nil ? "plus" : "pencil")
                }.buttonStyle(XePrimary(compact: true))
                    .disabled(trimmed.isEmpty || duplicate || trimmed.count > 32)
            }
            if duplicate {
                Text(t("已有同名场景，请换一个名称。", "This name is already in use."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func diagram(_ layout: DisplayLayout.Snapshot) -> some View {
        let frames = layout.members.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        let ink = XeUI.accentInk(scheme)
        let primary = layout.members.firstIndex(where: { $0.primary })
        return Canvas { context, size in
            guard bounds.width > 0, bounds.height > 0 else { return }
            let scale = min((size.width - 12) / bounds.width, (size.height - 12) / bounds.height)
            for (index, frame) in frames.enumerated() {
                let rect = CGRect(x: size.width / 2 + (frame.minX - bounds.midX) * scale,
                                  y: size.height / 2 + (frame.minY - bounds.midY) * scale,
                                  width: frame.width * scale, height: frame.height * scale)
                let inset = min(1, min(rect.width, rect.height) / 8)
                let screen = Path(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: inset * 2)
                context.fill(screen, with: .color(ink.opacity(index == primary ? 0.28 : 0.08)))
                context.stroke(screen, with: .color(ink), lineWidth: 1)
                if index == primary, rect.height > 6 {
                    let bar = CGRect(x: rect.minX + inset, y: rect.minY + inset,
                                     width: rect.width - inset * 2, height: 3)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(ink))
                }
            }
        }.frame(width: 86, height: 50)
            .background(ink.opacity(0.06), in: RoundedRectangle(cornerRadius: XeUI.innerRadius))
            .accessibilityHidden(true)
    }

    private func modes(_ scene: DisplayScenes.Scene) -> String {
        scene.layout.members.map { member in
            let title = member.primary ? lang.t("主屏", "Main") : lang.t("副屏", "Secondary")
            var parts = [title, "\(member.width) × \(member.height)"]
            if member.milliHz > 0 {
                parts.append((Double(member.milliHz) / 1000).formatted(.number.precision(.fractionLength(0...3))) + " Hz")
            }
            if let light = scene.lights[member.key] {
                parts.append(lang.t("亮度", "Brightness") + " \(light.percent)%")
            }
            return parts.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    private func row(_ scene: DisplayScenes.Scene) -> some View {
        let t = lang.t
        let count = scene.layout.members.count
        let lights = scene.lights.count
        let screens = count == 1 ? t("1 台显示器", "1 display") : t("\(count) 台显示器", "\(count) displays")
        let scope = lights == 0 ? t("仅排列和模式", "Layout & modes only") : t("亮度 \(lights)/\(count)", "Brightness \(lights)/\(count)")
        let automatic = Binding(get: { scenes.automatic == scene.id }, set: { enabled in
            scenes.setAutomatic(enabled ? scene.id : nil, lang: lang)
        })
        return HStack(spacing: 12) {
            diagram(scene.layout)
            VStack(alignment: .leading, spacing: 4) {
                Text(scene.name).font(.headline).lineLimit(2).truncationMode(.middle)
                Text(screens + " · " + scope).font(.callout).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine).accessibilityHint(modes(scene)).help(modes(scene))
            Spacer(minLength: 0)
            Toggle(t("自动预览", "Auto-preview"), isOn: automatic)
                .toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(t("自动预览「\(scene.name)」的排列和模式", "Auto-preview layout and modes for \(scene.name)"))
            Button(t("预览", "Preview")) {
                Task { await scenes.preview(scene, layoutOnly: scene.lights.isEmpty, lang: lang) }
            }.accessibilityLabel(t("预览「\(scene.name)」", "Preview \(scene.name)"))
            Menu {
                if !scene.lights.isEmpty {
                    Button(t("仅预览排列和模式", "Preview layout and modes only")) {
                        Task { await scenes.preview(scene, layoutOnly: true, lang: lang) }
                    }
                    Divider()
                }
                Button(t("重命名…", "Rename…")) {
                    renaming = scene.id
                    name = scene.name
                    editing = true
                }
                Button(t("删除…", "Delete…"), role: .destructive) { deleting = scene }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 24, height: 24)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(t("管理「\(scene.name)」", "Manage \(scene.name)"))
        }
    }

    private struct Countdown: View {
        let lang: Lang
        let id: UUID
        @ObservedObject var scenes: DisplayScenes

        var body: some View {
            let t = lang.t
            Label(t("\(scenes.seconds) 秒后自动还原", "Reverting in \(scenes.seconds) seconds"), systemImage: "timer")
                .monospacedDigit()
            ProgressView(value: Double(max(0, min(15, scenes.seconds))), total: 15)
                .tint(XeUI.brand).accessibilityHidden(true)
            HStack {
                if scenes.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(t("立即还原", "Revert now")) {
                    Task {
                        guard scenes.pending?.id == id, !scenes.busy else { return }
                        await scenes.revert(lang)
                    }
                }.keyboardShortcut(.cancelAction)
                Button(t("保留设置", "Keep settings")) {
                    Task {
                        guard scenes.pending?.id == id, scenes.seconds > 0, !scenes.busy else { return }
                        await scenes.confirm(lang)
                    }
                }.buttonStyle(XePrimary(compact: true)).disabled(scenes.seconds <= 0)
            }.disabled(scenes.busy)
        }
    }

    private func confirmation(_ scene: DisplayScenes.Scene) -> some View {
        let t = lang.t
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                diagram(scene.layout)
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("保留当前显示设置？", "Keep these display settings?")).font(.title3.bold())
                    Text(scene.name).lineLimit(2).foregroundStyle(.secondary)
                }
            }
            Countdown(lang: lang, id: scene.id, scenes: scenes)
        }.padding(22).frame(width: 420).interactiveDismissDisabled()
    }

    var body: some View {
        let t = lang.t
        Card(title: t("显示场景", "Display scenes"),
             subtitle: t("保存屏幕排列、显示模式和可读取的亮度。预览后有 15 秒确认。", "Save layout, modes and available brightness levels. Confirm a preview within 15 seconds."),
             icon: "rectangle.on.rectangle", tint: XeUI.accentInk(scheme)) {
            editor.disabled(locked)
            if scenes.busy || !scenes.status.isEmpty {
                HStack(spacing: 8) {
                    if scenes.busy { ProgressView().controlSize(.small) }
                    Text(scenes.status).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(scenes.items) { scene in
                Divider()
                row(scene).disabled(locked)
            }
            if !scenes.items.isEmpty {
                Text(t("顶栏标记主屏。可选一个场景在唤醒或重连时预览排列和模式，不改亮度。确认后生效。",
                       "The top bar marks the main display. On wake or reconnect, one scene can preview layout and modes without changing brightness. Confirm to keep."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(t("删除这个显示场景？", "Delete this display scene?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { scene in
            Button(t("删除", "Delete"), role: .destructive) {
                guard !locked else { return }
                scenes.remove(scene.id, lang: lang)
                if renaming == scene.id { finishEditing() }
            }
        } message: { scene in Text(scene.name) }
        .sheet(item: Binding(get: { scenes.pending }, set: { _ in })) { scene in
            confirmation(scene)
        }
    }
}
