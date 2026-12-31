import AppKit
import SwiftUI

enum QuickDisplayAction: String, CaseIterable, Sendable {
    case brighter, dimmer, volumeUp, volumeDown, mute, hidpi, nextFavorite

    func title(_ lang: Lang) -> String {
        switch self {
        case .brighter: lang.t("提高亮度", "Increase Brightness")
        case .dimmer: lang.t("降低亮度", "Decrease Brightness")
        case .volumeUp: lang.t("提高音量", "Increase Volume")
        case .volumeDown: lang.t("降低音量", "Decrease Volume")
        case .mute: lang.t("切换静音", "Toggle Mute")
        case .hidpi: lang.t("切换 HiDPI", "Toggle HiDPI")
        case .nextFavorite: lang.t("下一个收藏分辨率", "Next Favorite Resolution")
        }
    }

    func available(builtin: Bool, brightness: Bool = MenuOption.brightness.enabled,
                   hidpi: Bool = MenuOption.hidpi.enabled, resolution: Bool = MenuOption.resolution.enabled) -> Bool {
        switch self {
        case .brighter, .dimmer: brightness
        case .volumeUp, .volumeDown, .mute: !builtin
        case .hidpi: hidpi
        case .nextFavorite: resolution
        }
    }
}

struct QuickDisplayLayout {
    enum Placement: String, CaseIterable {
        case menu, pinned, hidden

        func title(_ lang: Lang) -> String {
            switch self {
            case .menu: lang.t("子菜单", "Submenu")
            case .pinned: lang.t("固定到顶层", "Pin to Top Level")
            case .hidden: lang.t("隐藏", "Hide")
            }
        }
    }

    private(set) var order: [QuickDisplayAction] = []
    var placement: [QuickDisplayAction: Placement] = [:]

    init(_ saved: [String] = []) {
        for entry in saved {
            let parts = entry.split(separator: ".")
            guard parts.count == 2, let action = QuickDisplayAction(rawValue: String(parts[0])),
                  let position = Placement(rawValue: String(parts[1])), placement[action] == nil else { continue }
            order.append(action)
            placement[action] = position
        }
        for action in QuickDisplayAction.allCases where placement[action] == nil {
            order.append(action)
            placement[action] = .menu
        }
    }

    var saved: [String] {
        order.map { $0.rawValue + "." + placement[$0, default: .menu].rawValue }
    }

    mutating func move(_ action: QuickDisplayAction, up: Bool, visible: [QuickDisplayAction]) {
        guard let index = visible.firstIndex(of: action) else { return }
        let neighbor = index + (up ? -1 : 1)
        guard visible.indices.contains(neighbor),
              let from = order.firstIndex(of: action),
              let to = order.firstIndex(of: visible[neighbor]) else { return }
        order.swapAt(from, to)
    }
}

struct QuickDisplay {
    let id: CGDirectDisplayID
    let name: String
    let key: String
    let builtin: Bool

    @MainActor static func connected() -> [Self] {
        let panels = DisplayHotKeyPanel.live()
        let screens: [Self] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            guard let panelKey = panels.first(where: { $0.id == id })?.key else { return nil }
            let key = "xe.displayMenu." + panelKey
            return Self(id: id, name: screen.localizedName, key: key, builtin: CGDisplayIsBuiltin(id) != 0)
        }
        let names = Dictionary(grouping: screens, by: \.name)
        return screens.map { screen in
            guard names[screen.name]?.count != 1 else { return screen }
            return Self(id: screen.id, name: "\(screen.name) · \(screen.id)", key: screen.key, builtin: screen.builtin)
        }
    }

    var layout: QuickDisplayLayout {
        QuickDisplayLayout(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    func current(in displays: [Self], action: QuickDisplayAction) -> Self? {
        let matches = displays.filter { $0.key == key }
        guard matches.count == 1, let display = matches.first, display.builtin == builtin,
              displays.filter({ $0.id == display.id }).count == 1,
              action.available(builtin: display.builtin),
              display.layout.placement[action] != .hidden else { return nil }
        return display
    }
}

@MainActor final class QuickDisplayMenu: NSObject {
    private static let shared = QuickDisplayMenu()

    private struct Command {
        let display: QuickDisplay
        let action: QuickDisplayAction
        let lang: Lang
    }

    static func append(to menu: NSMenu, lang: Lang) {
        append(to: menu, lang: lang, displays: QuickDisplay.connected())
    }

    static func append(to menu: NSMenu, lang: Lang, displays: [QuickDisplay]) {
        for display in displays {
            let layout = display.layout
            let submenu = NSMenu(title: display.name)
            for action in layout.order where action.available(builtin: display.builtin) {
                let position = layout.placement[action]
                guard position != .hidden else { continue }
                let pinned = position == .pinned
                let title = action.title(lang)
                let item = NSMenuItem(title: pinned ? "\(display.name) · \(title)" : title,
                                      action: #selector(invoke(_:)), keyEquivalent: "")
                item.target = shared
                item.representedObject = Command(display: display, action: action, lang: lang)
                (pinned ? menu : submenu).addItem(item)
            }
            guard !submenu.items.isEmpty else { continue }
            let parent = NSMenuItem(title: display.name, action: nil, keyEquivalent: "")
            if displays.count > 1 {
                parent.image = NSImage(systemSymbolName: display.builtin ? "laptopcomputer" : "display",
                                       accessibilityDescription: nil)
                parent.image?.isTemplate = true
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? Command,
              let display = command.display.current(in: QuickDisplay.connected(), action: command.action) else { return }
        QuickDisplayActions.run(command.action, displayID: display.id, lang: command.lang)
    }
}

struct QuickDisplayMenuSettings: View {
    let lang: Lang
    @State private var displays: [QuickDisplay] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.t("菜单操作", "Menu Actions")).fontWeight(.semibold)
            ForEach(displays, id: \.key) { display in
                QuickDisplayEditor(display: display, lang: lang)
            }
        }
        .onAppear { displays = QuickDisplay.connected() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = QuickDisplay.connected()
        }
    }
}

private struct QuickDisplayEditor: View {
    let display: QuickDisplay
    let lang: Lang
    @State private var layout: QuickDisplayLayout
    @FocusState private var focused: QuickDisplayAction?
    @AppStorage(MenuOption.brightness.key) private var brightness = MenuOption.brightness.initial
    @AppStorage(MenuOption.hidpi.key) private var hidpi = MenuOption.hidpi.initial
    @AppStorage(MenuOption.resolution.key) private var resolution = MenuOption.resolution.initial

    init(display: QuickDisplay, lang: Lang) {
        self.display = display
        self.lang = lang
        _layout = State(initialValue: display.layout)
    }

    var body: some View {
        DisclosureGroup(display.name) {
            let actions = layout.order.filter {
                $0.available(builtin: display.builtin, brightness: brightness, hidpi: hidpi, resolution: resolution)
            }
            Text(lang.t("选中操作名称后，按 ↑ 或 ↓ 调整顺序。", "Focus an action name and press ↑ or ↓ to reorder."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(actions, id: \.self) { action in
                HStack {
                    Text(action.title(lang))
                        .focusable()
                        .focused($focused, equals: action)
                        .onKeyPress(.upArrow) {
                            move(action, up: true, visible: actions)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            move(action, up: false, visible: actions)
                            return .handled
                        }
                        .accessibilityAction(named: Text(lang.t("上移", "Move Up"))) {
                            move(action, up: true, visible: actions)
                        }
                        .accessibilityAction(named: Text(lang.t("下移", "Move Down"))) {
                            move(action, up: false, visible: actions)
                        }
                    Spacer()
                    Picker(action.title(lang), selection: Binding(
                        get: { layout.placement[action, default: .menu] },
                        set: { layout.placement[action] = $0 }
                    )) {
                        ForEach(QuickDisplayLayout.Placement.allCases, id: \.self) { position in
                            Text(position.title(lang)).tag(position)
                        }
                    }.labelsHidden().fixedSize()
                }
            }
            Button(lang.t("恢复默认顺序和位置", "Reset Order and Placement")) {
                layout = QuickDisplayLayout()
            }
        }
        .onChange(of: layout.saved) { _, saved in
            UserDefaults.standard.set(saved, forKey: display.key)
        }
    }

    private func move(_ action: QuickDisplayAction, up: Bool, visible: [QuickDisplayAction]) {
        layout.move(action, up: up, visible: visible)
        focused = action
    }
}
