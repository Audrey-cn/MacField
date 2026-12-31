import SwiftUI
import Carbon

struct DisplayHotKeyPanel {
    let id: CGDirectDisplayID
    let key: String?
    let bounds: CGRect

    static func resolve(_ panels: [Self], target: String, point: CGPoint?, window: CGRect?) -> CGDirectDisplayID? {
        let matches: [Self]
        switch target {
        case "mouse":
            guard let point else { return nil }
            matches = panels.filter { $0.bounds.contains(point) }
        case "window":
            guard let window, !window.isEmpty, !window.isInfinite else { return nil }
            let areas = panels.map { panel in
                let overlap = panel.bounds.intersection(window)
                return overlap.isEmpty ? 0 : overlap.width * overlap.height
            }
            guard let best = areas.max(), best > 0 else { return nil }
            matches = zip(panels, areas).compactMap { $0.1 == best ? $0.0 : nil }
        default:
            matches = panels.filter { $0.key == target }
        }
        guard matches.count == 1, let key = matches[0].key,
              panels.filter({ $0.key == key }).count == 1,
              panels.filter({ $0.id == matches[0].id }).count == 1 else { return nil }
        return matches[0].id
    }

    static func live() -> [Self] {
        let screens = DisplayResolution.listScreens()
        return screens.compactMap { screen in
            let id = screen.id
            guard CGDisplayIsActive(id) != 0 else { return nil }
            let key = screen.role == .independent && CGDisplayIsInMirrorSet(id) == 0
                ? DisplayResolution.panelKey(screen, in: screens) : nil
            return Self(id: id, key: key, bounds: CGDisplayBounds(id))
        }
    }

    static func quartzFrame(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    @MainActor static func focusedWindow() -> CGRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let window = NSApp.keyWindow, window.isVisible, !window.isMiniaturized,
                  let primary = NSScreen.screens.first(where: {
                      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
                  }) else { return nil }
            return quartzFrame(window.frame, primaryTop: primary.frame.maxY)
        }
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let window = raw as! AXUIElement
        func read(_ attribute: String, _ type: AXValueType, _ output: UnsafeMutableRawPointer) -> Bool {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, attribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
            return AXValueGetValue(value as! AXValue, type, output)
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard read(kAXPositionAttribute, .cgPoint, &position), read(kAXSizeAttribute, .cgSize, &size),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: position, size: size)
    }
}

@MainActor final class DisplayHotKeys: ObservableObject {
    static let shared = DisplayHotKeys()
    static let actions: [QuickDisplayAction] = [.brighter, .dimmer, .volumeUp, .volumeDown, .mute, .hidpi, .nextFavorite]
    static let keys = ["A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D,
                       "E": kVK_ANSI_E, "F": kVK_ANSI_F, "G": kVK_ANSI_G, "H": kVK_ANSI_H,
                       "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
                       "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P,
                       "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T,
                       "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
                       "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z]
    static let modifiers = ["⌃⌥": controlKey | optionKey, "⌃⇧": controlKey | shiftKey,
                            "⌥⇧": optionKey | shiftKey, "⌃⌥⌘": controlKey | optionKey | cmdKey]
    struct BindingChoice: Codable, Equatable {
        var modifier = "⌃⌥"
        var key: String
    }
    static func duplicates(_ choices: [BindingChoice]) -> Set<Int> {
        Set(choices.indices.filter { index in
            choices.filter { $0 == choices[index] }.count > 1
        })
    }
    private let store: UserDefaults
    private var handler: EventHandlerRef?
    private var registered: [UInt32: EventHotKeyRef] = [:]
    private var generation: UInt32 = 0
    @Published var enabled: Bool {
        didSet {
            store.set(enabled, forKey: "displayHotKeys.enabled")
            refresh()
        }
    }
    @Published var choices: [BindingChoice] {
        didSet {
            store.set(try? JSONEncoder().encode(choices), forKey: "displayHotKeys.choices")
            refresh()
        }
    }
    @Published var target: String {
        didSet {
            store.set(target, forKey: "displayHotKeys.target")
            unavailable = false
        }
    }
    @Published private(set) var conflicts: Set<Int> = []
    @Published private(set) var unavailable = false
    @Published private(set) var handlerError = false

    init(store: UserDefaults = .standard) {
        self.store = store
        enabled = store.bool(forKey: "displayHotKeys.enabled")
        target = store.string(forKey: "displayHotKeys.target") ?? "mouse"
        let saved = store.data(forKey: "displayHotKeys.choices").flatMap {
            try? JSONDecoder().decode([BindingChoice].self, from: $0)
        }
        if let saved, saved.count == Self.actions.count, saved.allSatisfy({
            Self.keys[$0.key] != nil && Self.modifiers[$0.modifier] != nil
        }) {
            choices = saved
        } else {
            choices = ["K", "J", "U", "I", "M", "H", "F"].map { BindingChoice(key: $0) }
            if saved != nil || store.data(forKey: "displayHotKeys.choices") != nil { enabled = false }
        }
    }

    func start() {
        guard handler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == 0x5865484b else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<DisplayHotKeys>.fromOpaque(context).takeUnretainedValue()
            let id = identifier.id
            MainActor.assumeIsolated { owner.fire(id) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        handlerError = status != noErr
        refresh()
    }

    func stop() {
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        refresh()
    }

    private func refresh() {
        for ref in registered.values { UnregisterEventHotKey(ref) }
        registered.removeAll()
        conflicts = enabled ? Self.duplicates(choices) : []
        unavailable = false
        guard enabled, handler != nil else { return }
        generation &+= 1
        for (index, choice) in choices.enumerated() {
            guard !conflicts.contains(index),
                  let key = Self.keys[choice.key], let modifiers = Self.modifiers[choice.modifier] else {
                conflicts.insert(index)
                continue
            }
            let id = generation &* 8 &+ UInt32(index)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers),
                                             EventHotKeyID(signature: 0x5865484b, id: id),
                                             GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
            if status == noErr, let ref { registered[id] = ref }
            else { conflicts.insert(index) }
        }
    }

    func updateTargetAvailability(_ panels: [DisplayHotKeyPanel]) {
        guard target != "mouse", target != "window" else { return }
        unavailable = DisplayHotKeyPanel.resolve(panels, target: target, point: nil, window: nil) == nil
    }

    private func fire(_ id: UInt32) {
        guard registered[id] != nil else { return }
        let point = target == "mouse" ? CGEvent(source: nil)?.location : nil
        let window = target == "window" ? DisplayHotKeyPanel.focusedWindow() : nil
        let display = DisplayHotKeyPanel.resolve(DisplayHotKeyPanel.live(), target: target, point: point, window: window)
        unavailable = display == nil
        guard let display else { return }
        let lang = UserDefaults.standard.string(forKey: "interfaceLanguage").flatMap(Lang.init(rawValue:)) ?? .systemDefault
        QuickDisplayActions.run(Self.actions[Int(id % 8)], displayID: display, lang: lang)
    }
}

@MainActor struct DisplayHotKeySettings: View {
    let lang: Lang
    @ObservedObject private var shortcuts = DisplayHotKeys.shared
    @State private var panels: [DisplayHotKeyPanel] = []
    @State private var showBindings = false

    var body: some View {
        let t = lang.t
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(t("全局显示快捷键", "Global display shortcuts"), systemImage: "keyboard").fontWeight(.semibold)
                Spacer()
                Toggle(t("全局显示快捷键", "Global display shortcuts"), isOn: $shortcuts.enabled)
                    .labelsHidden().toggleStyle(.switch)
            }
            if shortcuts.enabled {
                targetPicker
                if shortcuts.handlerError { Text(t("快捷键服务启动失败", "Could not start shortcuts")).foregroundStyle(.orange) }
                if shortcuts.unavailable && (shortcuts.target == "mouse" || shortcuts.target == "window") {
                    Text(t("上次按键未能确定目标屏幕", "No unique display for the last shortcut")).foregroundStyle(.orange)
                }
                if !shortcuts.conflicts.isEmpty && !showBindings {
                    Text(t("部分快捷键冲突或无法注册", "Some shortcuts conflict or could not be registered"))
                        .font(.caption).foregroundStyle(.orange)
                }
                DisclosureGroup(t("自定义按键", "Customize keys"), isExpanded: $showBindings) {
                    bindings
                }
            }
        }
    }

    private var targetPicker: some View {
        let t = lang.t
        return VStack(alignment: .leading, spacing: 6) {
            Picker(t("目标屏幕", "Target display"), selection: $shortcuts.target) {
                Text(t("鼠标所在屏", "Under pointer")).tag("mouse")
                Text(t("前台窗口所在屏", "Focused window")).tag("window")
                ForEach(panels, id: \.id) { panel in
                    if let key = panel.key {
                        let screen = NSScreen.screens.first {
                            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == panel.id
                        }
                        Text("\(screen?.localizedName ?? t("显示器", "Display")) · \(Int(panel.bounds.minX)), \(Int(panel.bounds.minY))").tag(key)
                    }
                }
                if shortcuts.target != "mouse", shortcuts.target != "window", !panels.contains(where: { $0.key == shortcuts.target }) {
                    Text(t("指定面板不可用", "Selected panel unavailable")).tag(shortcuts.target)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            if shortcuts.target == "window" {
                Text(t("其他应用需要辅助功能权限。跨屏时取覆盖面积最大的屏幕。", "Other apps require Accessibility access. Uses the display with the largest window overlap."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { refreshPanels() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshPanels()
        }
    }

    private func refreshPanels() {
        let current = DisplayHotKeyPanel.live()
        panels = current
        shortcuts.updateTargetAvailability(current)
    }

    private var bindings: some View {
        let t = lang.t
        let names = [t("调亮", "Brighter"), t("调暗", "Dimmer"), t("音量加", "Volume up"),
                     t("音量减", "Volume down"), t("静音", "Mute"), "HiDPI", t("下一个收藏", "Next favorite")]
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 282, maximum: 374), spacing: 26)],
                  alignment: .leading, spacing: 9) {
            ForEach(names.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(names[index])
                        Spacer(minLength: 4)
                        Picker(names[index] + t("修饰键", " modifiers"), selection: $shortcuts.choices[index].modifier) {
                            ForEach(DisplayHotKeys.modifiers.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().frame(width: 84)
                        Picker(names[index] + t("按键", " key"), selection: $shortcuts.choices[index].key) {
                            ForEach(DisplayHotKeys.keys.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().frame(width: 62)
                    }
                    if shortcuts.conflicts.contains(index) {
                        Text(t("冲突或无法注册", "Conflict or unavailable")).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
    }
}
