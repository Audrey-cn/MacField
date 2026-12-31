import SwiftUI
import CoreGraphics

struct DisplayWhiteTable: Equatable {
    let red, green, blue: [CGGammaValue]

    var lowWhite: Float? {
        guard let white = red.last, white > 0, white <= 0.2, linear(white) else { return nil }
        return white
    }

    // A weaker or unrelated linear dimming curve can be deliberate.
    var matchesIncident: Bool {
        guard let level = lowWhite else { return false }
        return abs(level - 0.09765625) < 0.000001
    }

    func linear(_ white: Float) -> Bool {
        guard red.count >= 256, green.count == red.count, blue.count == red.count,
              red.first == 0, green.first == 0, blue.first == 0 else { return false }
        let step = white / Float(red.count - 1)
        let tolerance = min(0.000001, step / 100)
        return red.indices.allSatisfy { index in
            let expected = Float(index) * step
            return abs(red[index] - expected) <= tolerance &&
                   abs(green[index] - expected) <= tolerance &&
                   abs(blue[index] - expected) <= tolerance
        }
    }

    var normalized: Self {
        let ramp = red.indices.map { Float($0) / Float(red.count - 1) }
        return Self(red: ramp, green: ramp, blue: ramp)
    }

    // Relative tint only. A transfer table cannot establish a physical color temperature.
    var warmer: Self? {
        guard linear(1) else { return nil }
        return Self(red: red, green: green.map { $0 * 0.93 }, blue: blue.map { $0 * 0.80 })
    }

    static func read(_ id: CGDirectDisplayID) -> Self? {
        let capacity = CGDisplayGammaTableCapacity(id)
        guard (256...65536).contains(capacity) else { return nil }
        var red = [Float](repeating: .nan, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success,
              count == capacity else { return nil }
        return Self(red: red, green: green, blue: blue)
    }

    func write(_ id: CGDirectDisplayID) -> Bool {
        CGSetDisplayTransferByTable(id, UInt32(red.count), red, green, blue) == .success
    }
}

enum DisplayWarmth: Hashable {
    case off, temporary, night

    static func atNight(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 22 || hour < 7
    }

    enum Action: Equatable { case idle, begin, restore, relinquish }

    func action(atNight: Bool, owned: Bool, matches: Bool, eligible: Bool) -> Action {
        if owned {
            guard matches else { return .relinquish }
            return self == .off || (self == .night && !atNight) ? .restore : .idle
        }
        return self == .night && atNight && eligible ? .begin : .idle
    }
}

private struct WhitePointSnapshot: Equatable {
    let panel: VolumeDisplay
    let key: String
    let mode: DisplayResolution.ModeChoice
    let profile: DisplayColor.Profiles
    let table: DisplayWhiteTable

    @MainActor static func read(_ id: CGDirectDisplayID) -> Self? {
        guard let panel = VolumeDisplay.current(id),
              !DisplayResolution.isLANDesktop(id) else { return nil }
        let inventory = DisplayResolution.listScreens()
        let screens = NSScreen.screens.filter {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        guard screens.count == 1, let screen = screens.first,
              screen.maximumExtendedDynamicRangeColorComponentValue == 1,
              screen.maximumPotentialExtendedDynamicRangeColorComponentValue == 1,
              let profile = screen.colorSpace?.iccProfileData, !profile.isEmpty,
              let listing = inventory.first(where: { $0.id == id }), listing.role == .independent,
              let key = DisplayResolution.panelKey(listing, in: inventory),
              let mode = listing.current, let table = DisplayWhiteTable.read(id),
              VolumeDisplay.current(id) == panel else { return nil }
        return Self(panel: panel, key: key, mode: mode, profile: .init(id: id, active: profile), table: table)
    }

    func sameTarget(_ other: Self) -> Bool {
        panel == other.panel && key == other.key && mode == other.mode && profile == other.profile
    }
}

@MainActor final class WhitePointState: NSObject, ObservableObject {
    static let shared = WhitePointState()
    fileprivate struct Undo {
        let original: WhitePointSnapshot
        let applied: WhitePointSnapshot
    }
    @Published fileprivate private(set) var undo: [CGDirectDisplayID: Undo] = [:]

    @Published private(set) var revision = 0
    #if XE_GUI
    private var pending: Task<Void,Never>?
    private var checked = [CGDirectDisplayID:VolumeDisplay]()
    @Published fileprivate private(set) var warm = [CGDirectDisplayID:Undo]()
    private static let preference = "XeControl.nightWarmth"
    @Published private var nights = Set(UserDefaults.standard.stringArray(forKey: preference) ?? [])
    private var suspended = Set<String>()
    private var failedRestore = Set<String>()
    private var timer: Task<Void,Never>?
    private var sleeping = true
    private var wasNight = false

    func isWarm(_ id: CGDirectDisplayID) -> Bool { warm[id] != nil }

    fileprivate func selection(_ snapshot: WhitePointSnapshot) -> DisplayWarmth {
        if nights.contains(snapshot.key) { return .night }
        return isWarm(snapshot.panel.id) ? .temporary : .off
    }

    fileprivate func paused(_ key: String) -> Bool { suspended.contains(key) }

    private func eligible(_ id: CGDirectDisplayID) -> Bool {
        let light = DisplayLight.shared
        return !sleeping && !Self.otherDimmerRunning && !DisplayPreview.shared.blocked &&
            !DisplayScenes.shared.busy && !LAN.shared.busy && !light.busy && !light.adjusting &&
            (ScreenDimming.shared.levels[id] ?? 100) == 100 && undo[id] == nil
    }

    func start() {
        sleeping = false
        let center = NotificationCenter.default
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            center.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(schedule),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleep),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        schedule()
    }

    func stop() {
        sleep()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func sleep() {
        sleeping = true
        timer?.cancel()
        timer = nil
        pending?.cancel()
        for id in Array(warm.keys) { _ = endWarmth(id) }
    }

    @objc private func wake() {
        sleeping = false
        failedRestore.removeAll()
        checked.removeAll()
        schedule()
    }

    @objc private func clockChanged() {
        guard !sleeping else { return }
        reconcile()
    }

    @objc private func schedule() {
        guard !sleeping else { return }
        pending?.cancel()
        let ids = Set(NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let id = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  CGDisplayIsBuiltin(id) == 0 else { return nil }
            return id
        })
        let panels = ids.compactMap { VolumeDisplay.current($0) }
        checked = checked.filter { panels.contains($0.value) }
        undo = undo.filter { panels.contains($0.value.applied.panel) }
        for (id, change) in warm where !ids.contains(id) {
            warm[id] = nil
            suspended.remove(change.applied.key)
            failedRestore.remove(change.applied.key)
        }
        monitor()
        revision &+= 1
        let newIDs = ids.subtracting(checked.keys)
        pending = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            reconcile()
            for id in newIDs {
                guard !Task.isCancelled else { return }
                guard let first = WhitePointSnapshot.read(id) else { continue }
                #if arch(arm64) && XE_CONTROL && !XE_TEST
                if #available(macOS 27, *), first.table.linear(1),
                   first.profile.active == NSColorSpace.sRGB.iccProfileData,
                   let device = first.profile.device, device != first.profile.active,
                   first.profile.details.calibration == .absent,
                   let state = DisplayProfiles.read(id), state.custom != nil {
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                    guard !Task.isCancelled, !sleeping, warm[id] == nil, undo[id] == nil,
                          !DisplayLight.shared.busy, !DisplayLight.shared.adjusting,
                          !DisplayPreview.shared.reconnectPending, WhitePointSnapshot.read(id) == first else { continue }
                    // Mark before the write: ColorSync may itself post a screen change.
                    checked[id] = first.panel
                    do {
                        try DisplayProfiles.reapply(state,on:id,device:device)
                        try await Task.sleep(for:.seconds(1))
                        guard !Task.isCancelled, DisplayProfiles.read(id) == state else { continue }
                        if CGDisplayCopyColorSpace(id).copyICCData() as Data? == device {
                            NSLog("XeControl: existing ColorSync assignment verified after reconnect")
                        } else {
                            NSLog("XeControl: working space still differs after ColorSync refresh")
                        }
                    } catch is CancellationError { return }
                    catch { NSLog("XeControl: skipped ColorSync refresh or could not confirm assignment") }
                    revision &+= 1
                    continue
                }
                #endif
                guard first.table.lowWhite != nil else { checked[id] = first.panel; continue }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled else { return }
                checked[id] = first.panel
                revision &+= 1
                guard first.table.matchesIncident, first.profile.details.calibration == .absent,
                      eligible(id), warm[id] == nil else { continue }
                // Only read the backlight after finding a suspect table. Never raise it.
                let light = DisplayLight.shared
                guard !light.busy, !light.adjusting else { continue }
                await light.refresh()
                guard !Task.isCancelled, !light.busy, !light.adjusting,
                      let level = light.reading(id), level.channel == .ddc, level.percent >= 95,
                      eligible(id), warm[id] == nil else { continue }
                _ = apply(first, restoring: false)
                revision &+= 1
            }
            revision &+= 1
        }
    }

    fileprivate static var otherDimmerRunning: Bool {
        let tools = ["betterdisplay", "monitorcontrol", "lunar", "herf.flux", "shades", "vivid"]
        return NSWorkspace.shared.runningApplications.contains { app in
            guard let id = app.bundleIdentifier?.lowercased() else { return false }
            return tools.contains(where: id.contains)
        }
    }
    #endif

    fileprivate func apply(_ expected: WhitePointSnapshot, restoring: Bool) -> Bool {
        let id = expected.panel.id
        guard let current = WhitePointSnapshot.read(id), current == expected else { return false }
        #if XE_GUI
        checked[id] = current.panel
        #endif
        let next: DisplayWhiteTable
        if restoring {
            guard let saved = undo[id], saved.applied == current else { return false }
            next = saved.original.table
        } else {
            guard current.table.lowWhite != nil, current.profile.details.calibration == .absent else { return false }
            next = current.table.normalized
        }
        guard next.write(id) else { return false }
        if !restoring {
            // Keep the exact original available even if the first readback fails.
            let applied = WhitePointSnapshot(panel: current.panel, key: current.key, mode: current.mode,
                                             profile: current.profile, table: next)
            undo[id] = Undo(original: current, applied: applied)
        }
        guard let result = WhitePointSnapshot.read(id), result.sameTarget(current) else { return false }
        if restoring {
            guard result.table == next else { return false }
            undo[id] = nil
        } else {
            guard result.table.linear(1), result.table.red.count == next.red.count else { return false }
            undo[id] = Undo(original: current, applied: result)
        }
        return true
    }
}

@MainActor struct DisplayWhitePointNotice: View {
    let displayID: CGDirectDisplayID
    let lang: Lang
    @ObservedObject private var state = WhitePointState.shared
    @State private var snapshot: WhitePointSnapshot?
    @State private var failed = false

    var body: some View {
        let t = lang.t
        VStack(alignment: .leading, spacing: 5) {
            if let snapshot, snapshot.panel.id == displayID {
                if let level = snapshot.table.lowWhite {
                    Text(t("此屏白色输出只有", "White level is only") + " " +
                         level.formatted(.percent.precision(.fractionLength(1))) +
                         t("。其他软件可能正在主动调暗。", ". Another app may be dimming this display."))
                        .foregroundStyle(.orange)
                    if snapshot.profile.details.calibration == .absent {
                        Button(t("恢复此屏白色输出", "Normalize this display only")) { apply(snapshot, restoring: false) }
                    }
                } else if state.undo[displayID]?.applied == snapshot {
                    Button(t("撤销白色输出恢复", "Undo white level change")) { apply(snapshot, restoring: true) }
                }
            }
            if failed {
                Text(t("屏幕或曲线已变化，或读回校验失败。请检查当前显示效果。",
                       "Display or curve changed, or verification failed. Check the display."))
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .onAppear { refresh() }
        .onChange(of: state.revision) { _, _ in refresh() }
        .task(id: displayID) {
            // A running color manager can change the table without a display notification.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled else { return }
                if NSApp.isActive, let snapshot, DisplayWhiteTable.read(displayID) != snapshot.table {
                    refresh()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onChange(of: displayID) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        snapshot = WhitePointSnapshot.read(displayID)
        failed = false
    }

    private func apply(_ expected: WhitePointSnapshot, restoring: Bool) {
        let success = state.apply(expected, restoring: restoring)
        refresh()
        failed = !success
    }
}

#if XE_GUI
extension WhitePointState {
    private func monitor() {
        guard !sleeping, !nights.isEmpty || !warm.isEmpty else {
            timer?.cancel()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                reconcile()
            }
        }
    }

    private func reconcile() {
        let night = DisplayWarmth.atNight(Date())
        if night != wasNight {
            suspended.removeAll()
            wasNight = night
        }
        let ids = NSScreen.screens.compactMap {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        for id in ids where warm[id] != nil || (night && !nights.isEmpty) {
            guard let current = WhitePointSnapshot.read(id) else { continue }
            let change = warm[id]
            let action = selection(current).action(atNight: night, owned: change != nil,
                matches: change?.applied == current, eligible: !suspended.contains(current.key) && eligible(id))
            switch action {
            case .idle: break
            case .relinquish:
                warm[id] = nil
                suspended.insert(change?.applied.key ?? current.key)
                suspended.insert(current.key)
            case .restore:
                guard !failedRestore.contains(current.key) else { continue }
                if !endWarmth(id) { suspended.insert(current.key) }
            case .begin:
                guard current.table.warmer != nil, current.profile.details.calibration == .absent else { continue }
                if !beginWarmth(current) { suspended.insert(current.key) }
            }
        }
        monitor()
    }

    fileprivate func select(_ choice: DisplayWarmth, for expected: WhitePointSnapshot) -> Bool {
        let id = expected.panel.id
        guard WhitePointSnapshot.read(id) == expected else { return false }
        let key = expected.key
        guard warm[id] == nil || warm[id]?.applied == expected else { return false }
        suspended.remove(key)
        failedRestore.remove(key)
        if choice == .night { nights.insert(key) } else { nights.remove(key) }
        UserDefaults.standard.set(nights.sorted(), forKey: Self.preference)
        defer { monitor() }
        let active = choice == .temporary || (choice == .night && DisplayWarmth.atNight(Date()))
        if !active { return !isWarm(id) || endWarmth(id) }
        if isWarm(id) { return true }
        guard beginWarmth(expected) else {
            suspended.insert(key)
            return false
        }
        return true
    }

    private func beginWarmth(_ expected: WhitePointSnapshot) -> Bool {
        let id = expected.panel.id
        guard warm[id] == nil, eligible(id),
              expected.profile.details.calibration == .absent, let table = expected.table.warmer,
              WhitePointSnapshot.read(id) == expected, table.write(id) else { return false }
        let applied = WhitePointSnapshot(panel:expected.panel, key:expected.key, mode:expected.mode,
                                         profile:expected.profile, table:table)
        warm[id] = Undo(original:expected, applied:applied)
        revision &+= 1
        return WhitePointSnapshot.read(id) == applied
    }

    fileprivate func endWarmth(_ id: CGDirectDisplayID) -> Bool {
        guard let change = warm[id], let current = WhitePointSnapshot.read(id) else { return false }
        // Losing ownership to another app must never overwrite its new table.
        guard current == change.applied else {
            warm[id] = nil
            return false
        }
        guard change.original.table.write(id), WhitePointSnapshot.read(id) == change.original else {
            failedRestore.insert(current.key)
            return false
        }
        failedRestore.remove(current.key)
        warm[id] = nil
        revision &+= 1
        return true
    }
}

@MainActor struct DisplayColorControls: View {
    let displayID: CGDirectDisplayID
    let lang: Lang
    @ObservedObject private var state = WhitePointState.shared
    @State private var snapshot: WhitePointSnapshot?
    @State private var color: DisplayColor?
    @State private var failed = false
    @State private var managed = false

    var body: some View {
        let t = lang.t
        let active = state.isWarm(displayID)
        VStack(alignment:.leading, spacing:6) {
            if let color {
                Text(color.summary(lang)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if let snapshot, snapshot.panel.id == displayID,
               active || state.selection(snapshot) == .night ||
               (snapshot.table.linear(1) && color?.calibration == .absent) {
                let choice = state.selection(snapshot)
                Picker(t("暖色", "Warmth"), selection: Binding(get: { choice }, set: { next in
                    failed = !state.select(next, for: snapshot)
                    refresh()
                })) {
                    Text(t("关闭", "Off")).tag(DisplayWarmth.off)
                    Text(t("临时", "Temporary")).tag(DisplayWarmth.temporary)
                    Text(t("夜间 22–07", "Night 22–07")).tag(DisplayWarmth.night)
                }
                .pickerStyle(.segmented).controlSize(.small)
                .help(t("临时暖色在息屏或退出时还原。夜间按本地时间 22:00 至 07:00 生效。",
                        "Temporary warmth ends on sleep or quit. Night warmth runs from 22:00 to 07:00 local time."))
                if managed && !active {
                    Text(t("其他调光软件正在运行，已暂停暖色调节。","Warmth is unavailable while another dimmer is running."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                } else if choice == .night && !active && DisplayWarmth.atNight(Date()) {
                    Text(state.paused(snapshot.key) ? t("暖色已暂停，请重新选择。", "Paused. Select warmth again.") :
                        t("等待此屏可用。", "Waiting for this display."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if failed {
                Text(t("曲线已变化或无法验证，请检查此屏。","Curve changed or could not be verified. Check this display."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .task(id: displayID) {
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
            }
        }
    }

    private func refresh() {
        snapshot = WhitePointSnapshot.read(displayID)
        color = DisplayColor.read(displayID)
        managed = WhitePointState.otherDimmerRunning

    }
}
#endif
