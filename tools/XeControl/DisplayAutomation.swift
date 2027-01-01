import AppIntents
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct DisplaySceneEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Display Scene" }
    static var defaultQuery: DisplaySceneQuery { DisplaySceneQuery() }
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DisplaySceneQuery: EntityQuery {
    @MainActor func suggestedEntities() async throws -> [DisplaySceneEntity] {
        DisplayScenes.shared.items.map { DisplaySceneEntity(id: $0.id.uuidString, name: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [DisplaySceneEntity] {
        let scenes = try await suggestedEntities()
        return identifiers.compactMap { id in scenes.first { $0.id == id } }
    }
}

struct PreviewDisplaySceneIntent: AppIntent {
    static var title: LocalizedStringResource { "Preview Display Scene" }
    static var description: IntentDescription {
        "Preview a saved scene in XeControl. Confirm within 15 seconds or the previous settings return."
    }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Display Scene")
    var scene: DisplaySceneEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Preview \(\.$scene)")
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let automation = DisplayAutomation.shared
        guard let id = UUID(uuidString: scene.id),
              DisplayScenes.shared.items.contains(where: { $0.id == id }) else {
            throw PreviewError.missing
        }
        guard await automation.preview(id) else { throw PreviewError.unavailable }
        return .result(dialog: "Confirm in XeControl within 15 seconds to keep this scene.")
    }

    private enum PreviewError: LocalizedError {
        case missing, unavailable
        var errorDescription: String? {
            switch self {
            case .missing: "Choose a saved display scene."
            case .unavailable: "Could not start the preview. Check display connections and finish any other display operation."
            }
        }
    }
}

struct DisplaySceneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PreviewDisplaySceneIntent(), phrases: [
            "Preview \(\.$scene) in \(.applicationName)",
            "Preview a display scene in \(.applicationName)"
        ], shortTitle: "Preview Display Scene", systemImageName: "rectangle.on.rectangle")
    }
}

struct DisplayAppRules: Codable {
    struct Rule: Codable {
        let name: String
        let scene: UUID
    }

    var enabled = false
    var rules: [String: Rule] = [:]
    private var lastApp: String?

    mutating func activate(_ app: String?, ownID: String?, available: Bool) -> UUID? {
        guard app != ownID, app != lastApp else { return nil }
        lastApp = app
        guard enabled, available, let app else { return nil }
        return rules[app]?.scene
    }

    private enum CodingKeys: String, CodingKey { case enabled, rules }
}

@MainActor final class DisplayAutomation: NSObject, ObservableObject {
    static let shared = DisplayAutomation()
    private static let key = "xe.displayAppRules.v1"
    private let scenes = DisplayScenes.shared
    private var subscription: AnyCancellable?
    private var running = false
    @Published private(set) var settings: DisplayAppRules

    private override init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        settings = data.flatMap { try? JSONDecoder().decode(DisplayAppRules.self, from: $0) } ?? DisplayAppRules()
        super.init()
    }

    func start() {
        guard subscription == nil else { return }
        subscription = scenes.$items.sink { [weak self] items in
            self?.prune(Set(items.map(\.id)))
            DisplaySceneShortcuts.updateAppShortcutParameters()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func stop() {
        subscription = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.key)
    }

    private func prune(_ ids: Set<UUID>) {
        let kept = settings.rules.filter { ids.contains($0.value.scene) }
        guard kept.count != settings.rules.count else { return }
        settings.rules = kept
        save()
    }

    func enable(_ value: Bool) {
        settings.enabled = value
        save()
    }

    func setRule(_ id: String, name: String, scene: UUID?) {
        guard !id.isEmpty, id != Bundle.main.bundleIdentifier else { return }
        if let scene {
            guard scenes.items.contains(where: { $0.id == scene }) else { return }
            settings.rules[id] = .init(name: name, scene: scene)
        } else {
            settings.rules[id] = nil
        }
        save()
    }

    private var available: Bool {
        !running && !scenes.busy && scenes.pending == nil && !DisplayPreview.shared.blocked &&
        !LAN.shared.busy && !DisplayLight.shared.busy && !DisplayLight.shared.adjusting
    }

    @objc private func activated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let id = app?.bundleIdentifier
        let ready = available
        guard let scene = settings.activate(id, ownID: Bundle.main.bundleIdentifier, available: ready) else { return }
        Task {
            guard subscription != nil, settings.enabled, let id,
                  settings.rules[id]?.scene == scene,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
            _ = await preview(scene)
        }
    }

    func preview(_ id: UUID) async -> Bool {
        guard available, let scene = scenes.items.first(where: { $0.id == id }) else { return false }
        running = true
        defer { running = false }
        let lang = Lang(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "") ?? .systemDefault
        await scenes.preview(scene, layoutOnly: false, lang: lang)
        guard scenes.pending?.id == id else { return false }
        QuickDisplayActions.showGraphics()
        return true
    }
}

struct DisplayAutomationSettings: View {
    let lang: Lang
    @ObservedObject private var automation = DisplayAutomation.shared
    @ObservedObject private var scenes = DisplayScenes.shared
    @State private var choosing = false
    @State private var selected: UUID?
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if scenes.items.isEmpty {
                Text(lang.t("保存显示场景后可设置应用切换规则。", "Save a display scene to set up app rules."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                rules
            }
        }
        .onChange(of: scenes.items.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selected }) { selected = ids.first }
        }
    }

    private var rules: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(lang.t("切换应用时预览显示场景", "Preview display scenes when switching apps"),
                   isOn: Binding(get: { automation.settings.enabled }, set: { automation.enable($0) }))
            Text(lang.t("在图形页确认预览，15 秒内未确认会自动还原。",
                        "Confirm in Graphics within 15 seconds or the previous settings return."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(automation.settings.rules.keys.sorted(), id: \.self) { id in
                if let rule = automation.settings.rules[id] {
                    HStack {
                        Text(rule.name).help(id)
                        Spacer()
                        Picker(lang.t("场景", "Scene"), selection: Binding(get: { rule.scene },
                            set: { automation.setRule(id, name: rule.name, scene: $0) })) {
                            ForEach(scenes.items) { Text($0.name).tag($0.id) }
                        }.labelsHidden()
                        Button(lang.t("移除", "Remove")) {
                            automation.setRule(id, name: rule.name, scene: nil)
                        }
                    }
                }
            }
            HStack {
                Button(lang.t("选择应用…", "Choose App…")) { choosing = true }
                    .disabled(!scenes.items.contains(where: { $0.id == selected }))
                Picker(lang.t("场景", "Scene"), selection: $selected) {
                    Text(lang.t("选择场景", "Choose Scene")).tag(nil as UUID?)
                    ForEach(scenes.items) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.applicationBundle]) { result in
            guard case let .success(url) = result else { return }
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                  let selected, scenes.items.contains(where: { $0.id == selected }) else {
                error = lang.t("请选择其他应用和已保存的场景。", "Choose another app and a saved scene.")
                return
            }
            error = ""
            automation.setRule(id, name: url.deletingPathExtension().lastPathComponent, scene: selected)
        }
    }
}
