import AppKit
import Combine

// WindowServer can announce a reconnected pair at 1× before restoring
// the saved HiDPI mode. Only an actual wake or topology change can arm this.
struct SceneReconnect {
    let first: DisplayLayout.State

    init?(_ state: DisplayLayout.State?, previous: [String:CGDirectDisplayID]?, wake: Bool) {
        guard let state else { return nil }
        if !wake {
            // Removing a display is not a reconnect. A changed ID for a
            // surviving panel can also be a side effect of that removal.
            guard let previous, !Set(state.ids.keys).isSubset(of: previous.keys) ||
                  (state.ids.count == previous.count && state.ids != previous) else { return nil }
        }
        first = state
    }

    func candidate(_ current: DisplayLayout.State?, elapsed: Duration, userInput: Bool) -> DisplayLayout.State? {
        guard !userInput, elapsed >= .zero, elapsed <= .milliseconds(2500), let current, current.ids == first.ids else { return nil }
        if first == current { return current }
        guard first.layout.members.first(where: \.primary)?.key == current.layout.members.first(where: \.primary)?.key,
              current.layout.members.contains(where: { panel in
                  panel.pixelWidth == panel.width * 2 && panel.pixelHeight == panel.height * 2 &&
                  first.layout.members.contains {
                      $0.key == panel.key && $0.pixelWidth == $0.width && $0.pixelHeight == $0.height
                  }
              }) else { return nil }
        return current
    }
}

private extension DisplayLight.Value {
    func matchesSceneWrite(_ prior: Self) -> Bool {
        // Native brightness is rounded to whole percentages after a verified write.
        channel == .system ? abs(percent - prior.percent) <= 1 : self == prior
    }
}

@MainActor final class DisplayScenes: NSObject, ObservableObject {
    #if XE_TEST
    static let shared = DisplayScenes(store: UserDefaults(suiteName:"xe.scenes.tests." + UUID().uuidString)!)
    #else
    static let shared = DisplayScenes(store:.standard)
    #endif
    struct Scene: Identifiable, Equatable, Codable {
        let id: UUID
        var name: String
        let layout: DisplayLayout.Snapshot
        let lights: [String:DisplayLight.Value]
        var valid: Bool {
            !name.isEmpty && name.count <= 32 && layout.valid &&
            Set(lights.keys).isSubset(of:layout.members.map(\.key)) && lights.values.allSatisfy(\.valid)
        }
    }
    private struct Library: Codable { let items:[Scene]; let automatic:UUID? }
    private static let key = "xe.displayScenes.v1"
    private let store: UserDefaults
    private let light = DisplayLight.shared
    private let backend = DisplayPreview.Backend.live
    @Published private(set) var items = [Scene]()
    @Published private(set) var automatic: UUID?
    @Published private(set) var busy = false
    @Published private(set) var pending: Scene?
    @Published private(set) var seconds = 0
    @Published private(set) var status = ""
    private var timer: Task<Void,Never>?
    private var deadline: ContinuousClock.Instant?
    private var trigger: Task<Void,Never>?
    private var triggerQueuedAt: ContinuousClock.Instant?
    private var systemSleeping = false
    private var screensSleeping = false
    private var lastWake: ContinuousClock.Instant?
    private var suppressWake = false
    private var screens: [String:CGDirectDisplayID]?
    private var connections: [String:CGDirectDisplayID]?
    private var reveal: (() -> Void)?
    private var original: Scene?
    private var previewStart: ContinuousClock.Instant?
    private var previewLanguage = Lang.systemDefault
    private var needsRecovery = false
    private var panelEvidence: [CGDirectDisplayID:Data]?
    private var reports: Set<String>?
    private var locked: Bool { busy || pending != nil }
    private var safe: Bool { reports != nil && reports == backend.restartReports() && !backend.recovering() }

    init(store:UserDefaults) {
        self.store = store
        super.init()
        guard let data = store.data(forKey:Self.key),
              let library = try? JSONDecoder().decode(Library.self,from:data),
              Set(library.items.map(\.id)).count == library.items.count,
              library.items.allSatisfy(\.valid) else { return }
        items = library.items
        if items.contains(where:{ $0.id == library.automatic }) { automatic = library.automatic }
    }

    private func persist() {
        trigger?.cancel()
        suppressWake = lastWake != nil
        store.set(try? JSONEncoder().encode(Library(items:items,automatic:automatic)),forKey:Self.key)
    }

    private func unique(_ name:String, except id:UUID? = nil) -> String? {
        let value = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 32, !value.contains(where: { $0.isNewline }),
              !items.contains(where:{ $0.id != id && $0.name.localizedCaseInsensitiveCompare(value) == .orderedSame }) else { return nil }
        return value
    }

    private func capture(_ name:String, matching before:DisplayLayout.State?) -> Scene? {
        guard let before, DisplayLayout.state() == before else { return nil }
        return Scene(id:UUID(),name:name,layout:before.layout,lights:before.ids.compactMapValues(light.capture))
    }

    func save(_ name:String, lang:Lang) async {
        guard !locked, let value = unique(name) else { return }
        trigger?.cancel()
        suppressWake = lastWake != nil
        busy = true
        defer { busy = false }
        status = lang.t("正在读取屏幕…","Reading displays…")
        let before = DisplayLayout.state()
        await light.refresh()
        guard !DisplayPreview.shared.blocked, !LAN.shared.busy, !light.busy, let scene = capture(value,matching:before) else {
            status = lang.t("请结束共享或预览，并确认使用可识别的独立屏幕。","End sharing or preview and use identifiable independent displays.")
            return
        }
        items.append(scene)
        persist()
        status = lang.t("已保存「\(value)」。","Saved “\(value)”.")
    }

    func rename(_ id:UUID, to name:String, lang:Lang) {
        guard !locked, let i = items.firstIndex(where:{ $0.id == id }), let value = unique(name,except:id) else { return }
        items[i].name = value
        persist()
        status = lang.t("场景已重命名。","Scene renamed.")
    }

    func remove(_ id:UUID, lang:Lang) {
        guard !locked else { return }
        items.removeAll { $0.id == id }
        if automatic == id { automatic = nil }
        persist()
        status = lang.t("已删除场景。","Scene deleted.")
    }

    func setAutomatic(_ id:UUID?, lang:Lang) {
        guard !locked, id == nil || items.contains(where:{ $0.id == id }) else { return }
        automatic = id
        persist()
        status = id == nil ? lang.t("已关闭自动预览。","Automatic preview off.") :
            lang.t("唤醒或重连后将预览布局，需确认才能保留。","Wake or reconnect previews the layout. Confirm to keep it.")
    }

    // UUID and display number may follow a dock port across sleep. Keep the
    // original EDIDs only in memory and reject ambiguous external panels.
    private func evidence(_ ids: [String:CGDirectDisplayID]) -> [CGDirectDisplayID:Data]? {
        let panels = backend.screens()
        guard panels.count == ids.count else { return nil }
        var result = [CGDirectDisplayID:Data]()
        for panel in panels {
            guard let key = DisplayResolution.panelKey(panel,in:panels), ids[key] == panel.id else { return nil }
            if panel.isBuiltin { continue }
            guard let data = backend.edid(panel.id), DisplayPreview.strongIdentity(panel,edid:data),
                  panels.filter({ $0.vendorHex == panel.vendorHex && $0.modelHex == panel.modelHex &&
                      $0.serial == panel.serial }).count == 1 else { return nil }
            result[panel.id] = data
        }
        return result
    }

    private var awake: Bool { !systemSleeping && !screensSleeping }
    private var mayRestore: Bool {
        guard awake, safe, let connections else { return false }
        guard needsRecovery else { return true }
        guard let lastWake, !interrupted(since:lastWake), !LAN.shared.busy,
              !light.busy, !light.adjusting, let panelEvidence else { return false }
        return evidence(connections) == panelEvidence
    }

    private func compatible(_ scene:Scene) -> Bool {
        guard safe, let ids = DisplayLayout.resolve(scene.layout), ids == connections else { return false }
        return scene.lights.allSatisfy { key,value in ids[key].map { light.canApply(value,to:$0) } == true }
    }

    private struct LightResult {
        var applied: [String:DisplayLight.Value]
        var preserved = false
    }

    private func applyLights(_ scene:Scene, replacing previous:Scene, resetShades:Bool = false,
                             preserveChanges:Bool = false) async -> LightResult? {
        guard let connections, compatible(scene), mayRestore else { return nil }
        let expected = DisplayLayout.State(layout:scene.layout,ids:connections)
        var result = LightResult(applied:scene.lights)
        for (key,value) in scene.lights {
            guard mayRestore, self.connections == connections, DisplayLayout.state() == expected, let id = connections[key],
                  let current = light.capture(id) else { return nil }
            if current != value {
                // A layout change dismisses this app's software shades. Other
                // brightness changes during preview belong to the user.
                guard let prior = previous.lights[key], prior.channel == current.channel,
                      prior.port == current.port else { return nil }
                let reset = (resetShades || scene.layout != previous.layout) &&
                    current.channel == .software && current.percent == 100
                if !reset && !current.matchesSceneWrite(prior) {
                    guard preserveChanges else { return nil }
                    result.preserved = true
                    continue
                }
                // Store only our own verified writes. Native controls may round by 1%.
                guard await light.apply(value,to:id), let actual = light.capture(id) else { return nil }
                result.applied[key] = actual
            }
        }
        return mayRestore && self.connections == connections && DisplayLayout.state() == expected ? result : nil
    }

    private func finish(_ message:String) {
        timer?.cancel()
        timer = nil
        pending = nil
        deadline = nil
        seconds = 0
        previewStart = nil
        panelEvidence = nil
        needsRecovery = false
        original = nil
        connections = nil
        reports = nil
        DisplayPreview.shared.sceneActive = false
        status = message
    }

    private func undo(_ target:Scene, lang:Lang, layoutHandled:Bool = false) async {
        if needsRecovery, connections != nil, (!awake || pending == nil) {
            pending = target
            if awake { recoverAfterWake() }
            return
        }
        var restored: LightResult?
        if let old = original, let connections, mayRestore {
            let ready = layoutHandled
                ? DisplayLayout.state() == DisplayLayout.State(layout:old.layout,ids:connections)
                : await DisplayLayout.restore(old.layout,replacing:target.layout,ids:connections)
            if ready {
                await light.refresh()
                restored = await applyLights(old,replacing:target,preserveChanges:true)
            }
        }
        if let restored {
            finish(restored.preserved
                ? lang.t("已还原显示设置，保留了你调整的亮度。","Display settings restored. Your brightness changes were kept.")
                : lang.t("已还原原来的显示设置。","Previous display settings restored."))
        } else {
            finish(lang.t("无法确认完整还原，请检查系统显示设置和亮度。","Could not verify restoration. Check Displays and brightness."))
        }
    }

    private func interrupted(since start: ContinuousClock.Instant) -> Bool {
        // Check only event ages, never keystrokes. Include input during the
        // stability check and the asynchronous brightness scan.
        let elapsed = start.duration(to:.now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        #if XE_TEST
        return elapsed > .seconds(8) || testInput
        #else
        return elapsed > .seconds(8) || [CGEventType.leftMouseDown,.rightMouseDown,.keyDown,.leftMouseDragged,.scrollWheel].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0) < seconds
        }
        #endif
    }

    #if XE_TEST
    var testInput = false
    #endif

    func preview(_ scene:Scene, layoutOnly:Bool, lang:Lang, matching event:DisplayLayout.State? = nil,
                 started:ContinuousClock.Instant? = nil) async {
        guard !locked, !systemSleeping, !screensSleeping, items.contains(scene) else { return }
        let preview = DisplayPreview.shared
        guard !preview.blocked, !LAN.shared.busy, !light.busy else {
            status = lang.t("请先结束其他显示操作。","Finish other display operations first.")
            return
        }
        trigger?.cancel()
        suppressWake = lastWake != nil
        let before = event ?? DisplayLayout.state()
        previewStart = .now
        previewLanguage = lang
        connections = before?.ids
        preview.sceneActive = true
        busy = true
        defer { busy = false }
        reports = backend.restartReports()
        status = lang.t("正在检查显示设置…","Checking displays…")
        await light.refresh()
        guard awake, !needsRecovery, let before, connections == before.ids, let old = capture("",matching:before),
              safe, !LAN.shared.busy, !light.busy, !light.adjusting, !Task.isCancelled,
              started.map({ !interrupted(since:$0) }) ?? true else {
            finish(lang.t("无法安全读取当前布局，未切换。","Could not verify the current layout. No change made."))
            return
        }
        let lights = layoutOnly ? old.lights : old.lights.merging(scene.lights) { _,new in new }
        let target = Scene(id:scene.id,name:scene.name,layout:scene.layout,lights:lights)
        guard compatible(target), Set(lights.keys).isSubset(of:old.lights.keys) else {
            finish(lang.t("屏幕、模式或亮度通道不匹配。请检查连接或仅预览布局。","Display, mode or brightness route unavailable. Check connections or preview layout only."))
            return
        }
        panelEvidence = evidence(before.ids)
        original = old
        guard await DisplayLayout.apply(target.layout,from:old.layout,permanent:false,ids:before.ids,
                                        ownsPreview:{ self.connections == before.ids && !self.needsRecovery && self.safe }) else {
            await undo(target,lang:lang,layoutHandled:!needsRecovery)
            return
        }
        if !needsRecovery, connections != nil, target.layout != old.layout { await light.refresh() }
        guard !needsRecovery, started.map({ !interrupted(since:$0) }) ?? true,
              let applied = await applyLights(target,replacing:old), !needsRecovery else {
            await undo(target,lang:lang)
            return
        }
        status = lang.t("正在预览「\(scene.name)」。","Previewing “\(scene.name)”.")
        seconds = 15
        let end = ContinuousClock.now.advanced(by:.seconds(15))
        deadline = end
        pending = Scene(id:target.id,name:target.name,layout:target.layout,lights:applied.applied)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(250))
                guard !Task.isCancelled, let self, self.deadline == end else { return }
                let left = ContinuousClock.now.duration(to:end).components
                let value = max(0,Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0))
                if value != self.seconds { self.seconds = value }
                if value == 0 {
                    // Detach the timer before undo so finish cannot cancel its own task.
                    self.timer = nil
                    await self.revert(lang)
                    return
                }
            }
        }
    }

    func confirm(_ lang:Lang) async {
        guard !busy, let target = pending, let old = original, let deadline else { return }
        guard ContinuousClock.now < deadline else { await revert(lang); return }
        busy = true
        defer { busy = false }
        timer?.cancel()
        guard let connections, compatible(target) else {
            await undo(target,lang:lang)
            return
        }
        guard await DisplayLayout.apply(target.layout,from:old.layout,permanent:true,ids:connections,
                                        ownsPreview:{ self.connections == connections && !self.needsRecovery && self.safe }) else {
            await undo(target,lang:lang,layoutHandled:true)
            return
        }
        if old.layout != target.layout { await light.refresh() }
        let verified = needsRecovery ? nil : await applyLights(target,replacing:target,resetShades:old.layout != target.layout,
                                         preserveChanges:true)
        guard !needsRecovery, safe, self.connections == connections,
              DisplayLayout.state() == DisplayLayout.State(layout:target.layout,ids:connections) else {
            finish(lang.t("显示设置已变化，请检查当前布局。","Display settings changed. Check the current layout."))
            return
        }
        if let verified {
            finish(verified.preserved
                ? lang.t("已保留布局和你调整的亮度。","Kept the layout and your brightness changes.")
                : lang.t("已保留「\(target.name)」。","Kept “\(target.name)”."))
        } else {
            finish(lang.t("已保留布局，请检查亮度。","Layout kept. Check brightness."))
        }
    }

    func revert(_ lang:Lang) async {
        guard !busy, !needsRecovery || timer == nil, let target = pending else { return }
        busy = true
        defer { busy = false }
        timer?.cancel()
        timer = nil
        await undo(target,lang:lang)
    }

    func detached(_ id: CGDirectDisplayID, at event: ContinuousClock.Instant) {
        // CG queues its callback onto MainActor. An older removal can arrive
        // after AppKit already announced the new attachment with the same ID.
        if let triggerQueuedAt, event >= triggerQueuedAt, screens?.values.contains(id) == true {
            trigger?.cancel()
        }
        guard let previewStart, event >= previewStart, connections?.values.contains(id) == true else { return }
        invalidate()
    }

    private func invalidate() {
        // Do not let the next dock enumeration immediately start another
        // automatic preview after the current transaction lost ownership.
        trigger?.cancel()
        suppressWake = true
        if awake { lastWake = .now }
        connections = nil
        if !busy, pending != nil {
            finish(previewLanguage.t("屏幕连接已变化，请检查显示设置。","Display connection changed. Check Displays."))
        }
    }

    private func recoverAfterWake() {
        guard let target = pending, let old = original, let wake = lastWake else { return }
        timer = Task { [weak self] in
            var previous: DisplayLayout.State?
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                guard let self, self.needsRecovery, self.awake, self.lastWake == wake else { return }
                guard !self.interrupted(since:wake), self.safe else {
                    self.finish(self.previewLanguage.t("恢复已停止，请检查显示设置。","Recovery stopped. Check Displays."))
                    return
                }
                guard let live = DisplayLayout.state() else { previous = nil; continue }
                guard live.ids == self.connections, live.layout == target.layout || live.layout == old.layout else { break }
                if previous == live && !self.light.busy && !self.light.adjusting {
                    self.timer = nil
                    await self.revert(self.previewLanguage)
                    return
                }
                previous = live
            }
            guard !Task.isCancelled, let self else { return }
            self.invalidate()
        }
    }

    func watch(reveal: @escaping () -> Void) {
        guard self.reveal == nil else { return }
        self.reveal = reveal
        screens = DisplayLayout.state()?.ids
        NotificationCenter.default.addObserver(self,selector:#selector(changed(_:)),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(changed(_:)),
                name:name,object:nil)
        }
    }

    private var automaticAllowed: Bool {
        !systemSleeping && !screensSleeping && !locked && !DisplayPreview.shared.blocked &&
        !DisplayPreview.shared.reconnectPending && !LAN.shared.busy && !light.busy && !light.adjusting
    }

    @objc private func changed(_ note:Notification) {
        let name = note.name
        let waking = name == NSWorkspace.didWakeNotification || name == NSWorkspace.screensDidWakeNotification
        if name == NSWorkspace.willSleepNotification || name == NSWorkspace.screensDidSleepNotification {
            if awake { suppressWake = false }
            if name == NSWorkspace.willSleepNotification { systemSleeping = true }
            else { screensSleeping = true }
            suppressWake = suppressWake || locked || DisplayPreview.shared.blocked
            lastWake = nil
            trigger?.cancel()
            if connections != nil {
                needsRecovery = true
                deadline = nil
                timer?.cancel()
                timer = nil
                seconds = 0
            }
            return
        }
        if name == NSWorkspace.didWakeNotification { systemSleeping = false }
        if name == NSWorkspace.screensDidWakeNotification { screensSleeping = false }
        guard !systemSleeping, !screensSleeping else { return }
        let now = ContinuousClock.now
        let event = DisplayLayout.state()
        // Missing geometry during a mode switch is not a disconnect.
        defer { if let event { screens = event.ids } }
        if let event, let connections, event.ids != connections {
            invalidate()
            return
        }
        if !busy, let event, let pending, event.layout != pending.layout, event.layout != original?.layout {
            invalidate()
            return
        }
        // An unplug can supersede a queued wake without arming another
        // preview. Do not revive that earlier event if the cable returns.
        let changedIDs = event.map { $0.ids != screens } ?? false
        let recentWake = lastWake.flatMap { $0.duration(to:now) < .seconds(8) ? $0 : nil }
        if changedIDs { trigger?.cancel() }
        if waking {
            if recentWake != nil && !changedIDs { return }
            if recentWake == nil {
                if lastWake != nil { suppressWake = false }
                lastWake = now
                if needsRecovery { recoverAfterWake(); return }
                if suppressWake { return }
            }
        }
        if recentWake != nil && suppressWake { return }
        if recentWake == nil && !waking { suppressWake = false }
        guard automaticAllowed else { trigger?.cancel(); return }
        guard let id = automatic, let scene = items.first(where:{ $0.id == id }) else { return }
        let reconnect = SceneReconnect(event,previous:screens,wake:waking && recentWake == nil)
        guard reconnect != nil || (waking && event == nil) else { return }
        trigger?.cancel()
        let start = recentWake ?? now
        triggerQueuedAt = now
        trigger = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.triggerQueuedAt == now {
                    self.triggerQueuedAt = nil
                    self.trigger = nil
                }
            }
            var reconnect = reconnect
            let keys = Set(scene.layout.members.map(\.key))
            // Dock enumeration can finish silently after either wake or attach.
            // Only wait for missing panels, never accept a replacement in flight.
            while reconnect.map({ Set($0.first.ids.keys) != keys }) ?? true {
                if let reconnect, !Set(reconnect.first.ids.keys).isSubset(of:keys) { return }
                try? await Task.sleep(for:.milliseconds(200))
                guard !Task.isCancelled, self.automaticAllowed, !self.interrupted(since:start) else { return }
                if let current = DisplayLayout.state() {
                    self.screens = current.ids
                    if let previous = reconnect?.first.ids,
                       !previous.allSatisfy({ current.ids[$0.key] == $0.value }) { return }
                    reconnect = SceneReconnect(current,previous:nil,wake:true)
                }
            }
            guard let reconnect else { return }
            let observed = ContinuousClock.now
            try? await Task.sleep(for:.seconds(2))
            guard !Task.isCancelled, self.automatic == id, self.automaticAllowed else { return }
            guard let stable = reconnect.candidate(DisplayLayout.state(),elapsed:observed.duration(to:.now),
                                                    userInput:self.interrupted(since:start)) else { return }
            try? await Task.sleep(for:.milliseconds(350))
            guard !Task.isCancelled, self.automatic == id, self.automaticAllowed,
                  !self.interrupted(since:start),
                  self.items.contains(scene),
                  stable.layout != scene.layout, DisplayLayout.state() == stable,
                  DisplayLayout.resolve(scene.layout) != nil else { return }
            let lang = Lang(rawValue:UserDefaults.standard.string(forKey:"interfaceLanguage") ?? "") ?? .systemDefault
            self.trigger = nil
            await self.preview(scene,layoutOnly:true,lang:lang,matching:stable,started:start)
            if self.pending?.id == id { self.reveal?() }
        }
    }
}
