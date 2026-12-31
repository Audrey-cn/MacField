import SwiftUI
import AppKit

/// A compositor layer owned by this process. Never changes a color profile,
/// transfer table, DDC setting, display mode or another app's preferences.
@MainActor
final class ScreenDimming: NSObject, ObservableObject {
    struct Desktop: Equatable, Identifiable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let name: String
        let mirrored: Bool
        let generation: UInt64
    }
    @MainActor final class Shade: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        init(frame: CGRect) {
            super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: true)
            backgroundColor = .black
            isOpaque = false
            alphaValue = 0
            ignoresMouseEvents = true
            hasShadow = false
            hidesOnDeactivate = false
            canHide = false
            isReleasedWhenClosed = false
            isExcludedFromWindowsMenu = true
            isRestorable = false
            animationBehavior = .none
            level = .statusBar
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            setFrame(frame, display: false)
        }
    }

    static let shared = ScreenDimming()
    nonisolated static let minimum = 15
    @Published private(set) var desktops = [Desktop]()
    @Published private(set) var levels = [CGDirectDisplayID:Int]()
    @Published private(set) var failed = false
    private var generation: UInt64 = 0
    private(set) var sleeping = false
    private var panels = [CGDirectDisplayID:Shade]()
    private var marker: NSPanel?

    func identify(_ target: Desktop, title: String) {
        guard desktops.contains(target), inventory(generation) == desktops else { return }
        marker?.orderOut(nil)
        let frame = target.frame
        let rect = CGRect(x:frame.midX-150,y:frame.midY-42,width:300,height:84)
        let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],
                            backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.backgroundColor = .controlBackgroundColor
        let label = NSTextField(labelWithString:title)
        label.font = .systemFont(ofSize:24,weight:.semibold)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = CGRect(x:12,y:26,width:276,height:32)
        panel.contentView?.addSubview(label)
        marker = panel
        panel.orderFrontRegardless()
        Task { [weak self, weak panel] in
            try? await Task.sleep(for:.seconds(2))
            guard let self, let panel, self.marker === panel else { return }
            panel.orderOut(nil)
            self.marker = nil
        }
    }
    private let inventory: (UInt64) -> [Desktop]
    private let show: (Shade) -> Bool
    private let visible: (Shade) -> Bool

    private static func screens(_ generation: UInt64) -> [Desktop] {
        NSScreen.screens.compactMap { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  n.uint32Value != 0, CGDisplayIsActive(n.uint32Value) != 0,
                  !DisplayResolution.isLANDesktop(n.uint32Value), !screen.frame.isEmpty else { return nil }
            return Desktop(id:n.uint32Value, frame:screen.frame, name:screen.localizedName,
                           mirrored:CGDisplayIsInMirrorSet(n.uint32Value) != 0, generation:generation)
        }
    }

    override convenience init() {
        self.init(inventory: Self.screens) { panel in
            panel.orderFrontRegardless()
            return panel.isVisible
        }
    }

    init(inventory: @escaping (UInt64) -> [Desktop], visible: @escaping (Shade) -> Bool = { $0.isVisible },
         show: @escaping (Shade) -> Bool) {
        self.inventory = inventory
        self.show = show
        self.visible = visible
        super.init()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector:#selector(invalidate), name:NSApplication.didChangeScreenParametersNotification, object:nil)
        nc.addObserver(self, selector:#selector(invalidate), name:NSApplication.willTerminateNotification, object:nil)
        let ws = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(self, selector:#selector(powerChanged(_:)), name:event, object:nil)
        }
        ws.addObserver(self, selector:#selector(invalidate), name:NSWorkspace.sessionDidResignActiveNotification, object:nil)
        invalidate()
    }

    @objc private func powerChanged(_ event: Notification) {
        sleeping = event.name == NSWorkspace.willSleepNotification || event.name == NSWorkspace.screensDidSleepNotification
        invalidate()
    }

    @objc func invalidate() {
        generation &+= 1
        dismissPanels()
        let found = inventory(generation)
        desktops = Set(found.map(\.id)).count == found.count ? found : []
    }

    func resetAll() { invalidate() }

    func recheck() {
        if inventory(generation) != desktops { invalidate() }
    }

    private func dismissPanels() {
        marker?.orderOut(nil)
        marker = nil
        for panel in panels.values { panel.orderOut(nil) }
        panels.removeAll()
        levels = [:]
        failed = false
    }

    private func valid(_ target:Desktop, panel: Shade) -> Bool {
        target.generation == generation && panel.frame == target.frame && visible(panel)
    }

    func level(_ screen:Desktop) -> Int { levels[screen.id] ?? 100 }

    func adjust(_ target:Desktop, _ value:Double) {
        guard value.isFinite, value >= Double(Self.minimum), value <= 100,
              target.generation == generation, desktops.contains(target) else { return }
        let percent = Int(value.rounded())
        if percent == 100 {
            panels.removeValue(forKey:target.id)?.orderOut(nil)
            levels[target.id] = nil
            failed = false
            return
        }
        // A display can move before the screen-change notification arrives.
        guard inventory(generation) == desktops else { invalidate(); return }
        if let panel = panels[target.id] {
            guard valid(target,panel:panel) else { invalidate(); failed = true; return }
            if levels[target.id] == percent { return }
            panel.alphaValue = CGFloat(100 - percent) / 100
        } else {
            let panel = Shade(frame:target.frame)
            panel.alphaValue = CGFloat(100 - percent) / 100
            guard panel.frame == target.frame, show(panel), valid(target,panel:panel),
                  inventory(generation) == desktops else {
                panel.orderOut(nil)
                invalidate()
                failed = true
                return
            }
            panels[target.id] = panel
        }
        levels[target.id] = percent
        failed = false
    }
}

// DisplayServices is optional. Never guess a DDC bus from a screen index.
@MainActor private enum NativeLight {
    typealias Read = @convention(c) (UInt32,UnsafeMutablePointer<Float>) -> Int32
    typealias Write = @convention(c) (UInt32,Float) -> Int32
    static let api:(Read,Write)? = {
        guard let lib=dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",RTLD_LOCAL|RTLD_LAZY),
              let get=dlsym(lib,"DisplayServicesGetBrightness"),
              let set=dlsym(lib,"DisplayServicesSetBrightness") else { return nil }
        return (unsafeBitCast(get,to:Read.self),unsafeBitCast(set,to:Write.self))
    }()
    static func read(_ id:UInt32) -> Double? {
        var value:Float=0
        guard let api, CGDisplayIsActive(id) != 0, api.0(id,&value)==0,
              value.isFinite, (0...1).contains(value) else { return nil }
        return Double(value)*100
    }
}

#if XE_GUI
import CryptoKit
import Combine

@MainActor final class DisplayLight: ObservableObject {
    enum Channel: String, Codable, Sendable { case system, software, ddc }
    struct Value: Codable, Equatable, Sendable {
        let channel: Channel
        var percent: Int
        var port: String? = nil
        var valid: Bool {
            (0...100).contains(percent) && (channel != .software || percent >= ScreenDimming.minimum)
            && (channel == .ddc ? port?.count == 64 : port == nil)
        }
    }

    struct Route: Equatable {
        let frame: UInt64
        let key: String

        static func read(_ endpoint: UInt64) -> Self? {
            var path = [CChar](repeating:0,count:4096)
            let capacity = UInt32(path.count)
            let frame = xeDDCFramebuffer(endpoint,&path,capacity)
            guard frame != 0, path[0] != 0 else { return nil }
            let digest = SHA256.hash(data:Data(path.prefix { $0 != 0 }.map { UInt8(bitPattern:$0) }))
            return Self(frame:frame,key:digest.map { String(format:"%02x",$0) }.joined())
        }

        // The same framebuffer must appear exactly once on both sides.
        func unique(in frames:[UInt64], routes:[Route]) -> Bool {
            frame != 0 && frames.filter { $0 == frame }.count == 1 &&
            routes.filter { $0.frame == frame }.count == 1 &&
            routes.filter { $0.key == key }.count == 1 && routes.contains(self)
        }
    }

    // Keep panel data in memory only. Recheck the live display set immediately
    // before I²C writes as AppKit notifications can arrive after a hot plug.
    private struct Connection: Equatable, Sendable {
        let id, vendor, model, serial, source: UInt32
        let mirrored: Bool
        let frame: UInt64

        static func current() -> [Self]? {
            guard let outputs = DisplayResolution.online() else { return nil }
            return outputs.map { output in
                let id = output.id
                return Self(id:id,vendor:CGDisplayVendorNumber(id),model:CGDisplayModelNumber(id),
                            serial:CGDisplaySerialNumber(id),source:output.source,mirrored:output.mirrored,
                            frame:xeDisplayFramebuffer(id))
            }.sorted { $0.id < $1.id }
        }
    }

    static let shared = DisplayLight()
    private let dim = ScreenDimming.shared
    private var snapshot = [ScreenDimming.Desktop]()
    private var connections: [Connection]?
    @Published private var native = [UInt32:Int]()
    private var systemReadbacks = [CGDirectDisplayID:Task<Void,Never>]()
    private var routes = [UInt64:Route]()
    #if arch(arm64)
    private var proxies = [UInt64:VolumeDisplay]()
    #endif
    private var bindings = [UInt32:UInt64]()
    private var pending: Brightness.PendingTransfer?
    private var scan: Task<Void,Never>?
    private var subscription: AnyCancellable?
    private var revision = 0
    private var worker: Task<Void,Never>?
    private var rescanPending = false
    @Published private(set) var edits = BrightnessEdits()
    @Published private(set) var writeFailures = [UInt32:Brightness.Outcome]()
    @Published private(set) var ports = [Brightness]()
    @Published private(set) var fault: Brightness.Fault?
    @Published private(set) var outcome: Brightness.Outcome?
    private var activity = 0
    private var visibleRows = [ObjectIdentifier:ScreenDimming.Desktop]()
    private var polling: Task<Void,Never>?
    private var settle: Task<Void,Never>?
    private var nextContrast = [UInt32: ContinuousClock.Instant]()
    @Published fileprivate private(set) var lowContrast = Set<UInt32>()
    @Published private(set) var busy = false {
        didSet { if busy { activity &+= 1 } }
    }
    @Published private(set) var scanning = false
    @Published private(set) var nativeFailure: UInt32?

    private init() {
        subscription = dim.$desktops.dropFirst().sink { [weak self] _ in self?.invalidate() }
    }

    private func invalidate() {
        revision &+= 1
        settle?.cancel()
        settle = nil
        for task in systemReadbacks.values { task.cancel() }
        systemReadbacks.removeAll()
        nextContrast.removeAll()
        lowContrast.removeAll()
        edits = BrightnessEdits()
        writeFailures = [:]
        worker?.cancel()
        worker = nil
        pending?.cancel()
        scan?.cancel()
        scan = nil
        scanning = false
        snapshot = []
        connections = nil
        bindings = [:]
        routes = [:]
        #if arch(arm64)
        proxies = [:]
        #endif
        native = [:]
        nativeFailure = nil
        ports = []
        fault = nil
        outcome = nil
    }

    fileprivate func prepare() async {
        guard !dim.sleeping, snapshot != dim.desktops else { return }
        let event = revision
        await refresh()
        // USB-C video may return before its DDC endpoint. Retry once per
        // topology, without switching channels during a user adjustment.
        guard revision == event, event > 0, settle == nil, missingExternal else { return }
        let marker = activity
        settle = Task {
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            guard revision == event, activity == marker, missingExternal,
                  dim.levels.isEmpty, !busy, !adjusting, !dim.sleeping, !scanning,
                  writeFailures.isEmpty else { return }
            await refresh()
        }
    }

    private var missingExternal: Bool {
        snapshot.contains { !$0.mirrored && CGDisplayIsBuiltin($0.id) == 0 &&
            native[$0.id] == nil && bindings[$0.id] == nil }
    }

    func refresh() async {
        guard !dim.sleeping else { return }
        if let scan { await scan.value; return }
        if busy || worker != nil {
            rescanPending = true
            return
        }
        rescanPending = false
        activity &+= 1
        let start = revision
        let work = Task {
            guard !Task.isCancelled, start == revision else { return }
            scanning = true
            defer {
                if start == revision { scanning = false; scan = nil }
            }
            let desktops = dim.desktops
            native = [:]
            nativeFailure = nil
            writeFailures = [:]
            fault = nil
            outcome = nil
            bindings = [:]
            routes = [:]
            ports = []
            connections = Connection.current()
            snapshot = desktops
            for d in desktops where !d.mirrored && CGDisplayIsAsleep(d.id) == 0 {
                if let value = NativeLight.read(d.id) { native[d.id] = Int(value.rounded()) }
            }
            #if arch(arm64)
            proxies = [:]
            let screens = DisplayResolution.listScreens()
            for screen in screens where !screen.isBuiltin && !screen.mirrored && native[screen.id] == nil && CGDisplayIsAsleep(screen.id) == 0 {
                guard let key = DisplayResolution.panelKey(screen,in:screens),
                      let proxy = VolumeDisplay.current(screen.id),
                      let sample = await Self.transfer(proxy,.brightness),
                      start == revision, snapshot == desktops, connections == Connection.current(),
                      proxy == VolumeDisplay.current(screen.id), proxies[sample.id] == nil else { continue }
                let hash = SHA256.hash(data:Data(("dcp:" + key).utf8))
                routes[sample.id] = Route(frame:sample.id,key:hash.map { String(format:"%02x",$0) }.joined())
                proxies[sample.id] = proxy
                bindings[screen.id] = sample.id
                ports.append(sample)
            }
            #else
            guard !desktops.isEmpty, !Brightness.builtInOnly,
                  let result = await Brightness.readInBackground(),
                  start == revision, desktops == dim.desktops else { return }
            guard let connections, connections == Connection.current() else {
                fault = .scanFailed
                return
            }
            ports = result.levels
            fault = result.fault
            guard !ports.isEmpty else { return }
            for p in ports { routes[p.id] = Route.read(p.id) }
            guard routes.count == ports.count else { return }
            let screens = DisplayResolution.listScreens()
            let frames = screens.map { xeDisplayFramebuffer($0.id) }
            for (s,frame) in zip(screens,frames) where frame != 0 && !s.mirrored && !s.isBuiltin {
                guard DisplayResolution.panelKey(s,in:screens) != nil,
                      let route = routes.first(where:{ $0.value.frame == frame }),
                      route.value.unique(in:frames,routes:Array(routes.values)) else { continue }
                bindings[s.id] = route.key
            }
            #endif
        }
        scan = work
        await work.value
    }

    #if arch(arm64)
    // Re-read the register and verify the live DCP proxy before any write.
    private static func transfer(_ display:VolumeDisplay, _ feature:VolumeVCP,
                                 sample:Brightness? = nil, percent:Int? = nil,
                                 expectedConnections:[Connection]? = nil) async -> Brightness? {
        let token = Brightness.PendingTransfer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Brightness.io.async {
                    let previous = sample.map { VolumeDisplay.Sample(endpoint:$0.id,
                        reading:.init(value:$0.value,maximum:$0.maximum)) }
                    let target = percent.flatMap { sample?.requested($0)?.value }
                    guard token.wanted(), percent == nil || target != nil,
                          let value = try? display.access(feature,expected:previous,restore:target,connected:token.wanted),
                          expectedConnections == nil || Connection.current() == expectedConnections else {
                        continuation.resume(returning:nil)
                        return
                    }
                    continuation.resume(returning:Brightness(id:value.endpoint,value:value.reading.value,maximum:value.reading.maximum))
                }
            }
        } onCancel: { token.cancel() }
    }

    private func writeProxy(_ proxy: VolumeDisplay, _ feature: VolumeVCP, _ sample:Brightness, _ percent:Int) async -> Brightness? {
        guard !busy, !scanning, !Task.isCancelled, snapshot == dim.desktops,
              proxies[sample.id] == proxy, connections != nil, connections == Connection.current() else { return nil }
        busy = true
        let start = revision
        defer {
            busy = false
            if worker == nil && rescanPending { Task { await refresh() } }
        }
        let result = await Self.transfer(proxy,feature,sample:sample,percent:percent)
        guard start == revision, connections == Connection.current(), proxy == VolumeDisplay.current(proxy.id) else { return nil }
        return result
    }
    #endif

    func capture(_ id:CGDirectDisplayID) -> Value? {
        guard !busy, worker == nil else { return nil }
        return reading(id)
    }

    func refreshSystemLevel(_ id:CGDirectDisplayID) {
        guard !adjusting, !scanning, !busy, native[id] != nil, let actual = NativeLight.read(id) else { return }
        let rounded = Int(actual.rounded())
        if native[id] != rounded { native[id] = rounded }
    }

    // The system can keep adapting for several seconds after accepting a write.
    // Sample the settled level without ever writing it back.
    private func followSystemLevel(_ id: CGDirectDisplayID) {
        systemReadbacks[id]?.cancel()
        systemReadbacks[id] = Task { [weak self] in
            for delay in 1...3 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.refreshSystemLevel(id)
            }
            self?.systemReadbacks[id] = nil
        }
    }

    func waitForAdjustment() async { await worker?.value }

    func reading(_ id:CGDirectDisplayID) -> Value? {
        guard let d = dim.desktops.first(where:{ $0.id == id }),
              snapshot == dim.desktops else { return nil }
        if dim.level(d) < 100 { return Value(channel:.software,percent:dim.level(d)) }
        if let value = native[id] { return Value(channel:.system,percent:value) }
        if let endpoint = bindings[id], let p = ports.first(where:{ $0.id == endpoint }),
           let route = routes[endpoint] { return Value(channel:.ddc,percent:p.percent,port:route.key) }
        return scanning || writeFailures[id] != nil || nativeFailure == id ? nil : Value(channel:.software,percent:100)
    }

    func change(_ target:Value, on screen:ScreenDimming.Desktop) {
        guard !scanning, writeFailures[screen.id] == nil, dim.desktops.contains(screen), target.valid,
              let current = reading(screen.id), current.channel == target.channel,
              current.port == target.port else { return }
        if target.channel == .software {
            dim.adjust(screen,Double(target.percent))
            return
        }
        guard !busy || worker != nil else { return }
        edits.submit(screen.id,target)
        guard worker == nil else { return }
        let start = revision
        worker = Task {
            while start == revision, !Task.isCancelled, let edit = edits.next() {
                let id = edit.id
                let applied = reading(id) == edit.value ? true : await applyNow(edit.value,to:id)
                guard start == revision else { return }
                edits.finish()
                if !applied {
                    writeFailures[id] = edit.value.channel == .ddc ? outcome ?? .unchanged : .unconfirmed
                    for item in edits.waiting where reading(item.id)?.channel != item.value.channel && item.id != id {
                        writeFailures[item.id] = .unchanged
                    }
                    edits.waiting.removeAll { writeFailures[$0.id] != nil }
                }
                // Let the monitor settle and coalesce motion during verification.
                if edit.value.channel == .ddc { try? await Task.sleep(for:.milliseconds(150)) }
            }
            guard start == revision else { return }
            worker = nil
            if rescanPending { await refresh() }
        }
    }

    func canApply(_ value:Value,to id:CGDirectDisplayID) -> Bool {
        worker == nil && allowed(value,to:id)
    }

    private func allowed(_ value:Value,to id:CGDirectDisplayID) -> Bool {
        guard value.valid, !Task.isCancelled, !scanning, !busy, writeFailures[id] == nil,
              let current = reading(id), current.channel == value.channel, current.port == value.port,
              !dim.sleeping, CGDisplayIsAsleep(id) == 0, CGDisplayIsOnline(id) != 0 else { return false }
        switch value.channel {
        case .software: return true
        case .system:
            return connections != nil && connections == Connection.current() &&
                NativeLight.read(id) != nil && CGDisplayIsInMirrorSet(id) == 0
        case .ddc:
            guard let endpoint = bindings[id], let route = routes[endpoint] else { return false }
            #if arch(arm64)
            return connections != nil && connections == Connection.current() &&
                route.frame == endpoint && proxies[endpoint] != nil && proxies[endpoint] == VolumeDisplay.current(id)
            #else
            return connections != nil && connections == Connection.current() &&
                CGDisplayIsInMirrorSet(id) == 0 && xeDisplayFramebuffer(id) == route.frame &&
                Route.read(endpoint) == route
            #endif
        }
    }

    @discardableResult
    func apply(_ value:Value,to id:CGDirectDisplayID) async -> Bool {
        guard worker == nil else { return false }
        return await applyNow(value,to:id)
    }

    private func applyNow(_ value:Value,to id:CGDirectDisplayID) async -> Bool {
        if value.channel == .ddc { outcome = nil }
        guard allowed(value,to:id), let d = snapshot.first(where:{ $0.id == id }) else { return false }
        switch value.channel {
        case .software:
            dim.adjust(d,Double(value.percent))
            return !dim.failed && dim.desktops.contains(d) && dim.level(d) == value.percent
        case .system:
            guard let api = NativeLight.api, api.1(id,Float(value.percent)/100) == 0,
                  let actual = NativeLight.read(id), dim.desktops.contains(d) else {
                native[id] = nil
                nativeFailure = id
                return false
            }
            native[id] = Int(actual.rounded())
            let verified = abs(actual - Double(value.percent)) <= 1
            nativeFailure = verified ? nil : id
            if verified { followSystemLevel(id) }
            return verified
        case .ddc:
            guard let p = ports.first(where:{ $0.id == bindings[id] }) else { return false }
            return await write(p,value.percent)
        }
    }

    var manual: [Brightness] {
        ports.filter { p in !bindings.values.contains(p.id) }
    }

    fileprivate var canObserve: Bool {
        #if !XE_LIGHT_PROBE
        guard !DisplayPreview.shared.blocked, !DisplayScenes.shared.busy, !LAN.shared.busy else { return false }
        #endif
        return !dim.sleeping && NSApp.isActive && !busy && !adjusting && scan == nil && !Task.isCancelled
    }

    // A single pass serves all visible rows, even across multiple windows.
    fileprivate func observe(_ view:NSView, screen:ScreenDimming.Desktop?) {
        let key = ObjectIdentifier(view)
        guard visibleRows[key] != screen else { return }
        visibleRows[key] = screen
        if visibleRows.isEmpty {
            polling?.cancel()
            polling = nil
        } else if polling == nil {
            polling = Task {
                // Let transient activation and simultaneous row mounts settle.
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
                while !Task.isCancelled {
                    for row in snapshot where visibleRows.values.contains(row) {
                        guard !Task.isCancelled else { return }
                        guard canObserve else { break }
                        if native[row.id] != nil {
                            refreshSystemLevel(row.id)
                        } else if let value = await readLevel(on:row,feature:.brightness),
                                  canObserve, visibleRows.values.contains(row),
                                  let index = ports.firstIndex(where: { $0.id == value.id }),
                                  ports[index] != value {
                            if case .verified(let prior) = outcome, prior.id == value.id { outcome = nil }
                            ports[index] = value
                        }
                        if canObserve, bindings[row.id] != nil, visibleRows.values.contains(row),
                           nextContrast[row.id].map({ $0 <= .now }) ?? true {
                            // Contrast needs a much slower cadence than the slider.
                            nextContrast[row.id] = .now + .seconds(30)
                            _ = await contrast(on:row)
                        }
                    }
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                }
            }
        }
    }

    // Reads never claim the UI's write lock. A write, rescan or hot-plug that
    // overtakes a queued read invalidates the sample, even if already finished.
    private func readLevel(on screen:ScreenDimming.Desktop, feature:VolumeVCP) async -> Brightness? {
        let id = screen.id, start = revision, serial = activity
        guard !Task.isCancelled, scan == nil, snapshot.contains(screen),
              let light = capture(id), light.channel == .ddc, writeFailures[id] == nil,
              let endpoint = bindings[id], let connections, let route = routes[endpoint] else { return nil }
        #if arch(arm64)
        guard let proxy = proxies[endpoint] else { return nil }
        let sample = await Self.transfer(proxy,feature,expectedConnections:connections)
        #else
        let token = Brightness.PendingTransfer()
        let sample:Brightness? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Brightness.io.async {
                    var raw = XeDDCReading()
                    guard token.wanted(), Route.read(endpoint) == route,
                          (feature == .brightness ? xeDDCReadBrightness(endpoint,&raw) : xeDDCReadContrast(endpoint,&raw)) == 0,
                          raw.endpoint == endpoint, Connection.current() == connections else {
                        continuation.resume(returning:nil)
                        return
                    }
                    continuation.resume(returning:Brightness(id:endpoint,value:Int(raw.current),maximum:Int(raw.maximum)))
                }
            }
        } onCancel: { token.cancel() }
        #endif
        guard !Task.isCancelled, revision == start, activity == serial, bindings[id] == endpoint,
              routes[endpoint] == route, capture(id) == light, sample?.id == endpoint else { return nil }
        return sample
    }

    func contrast(on screen:ScreenDimming.Desktop) async -> Brightness? {
        let sample = await readLevel(on:screen,feature:.contrast)
        if let sample {
            let low = sample.percent < 20
            if low != lowContrast.contains(screen.id) {
                if low { lowContrast.insert(screen.id) } else { lowContrast.remove(screen.id) }
            }
            nextContrast[screen.id] = .now + .seconds(low ? 4 : 30)
        }
        return sample
    }

    func setContrast(_ sample:Brightness, percent:Int, on screen:ScreenDimming.Desktop) async -> Brightness? {
        let id = screen.id
        guard snapshot.contains(screen), let light = capture(id), light.channel == .ddc,
              bindings[id] == sample.id, canApply(light,to:id),
              let route = routes[sample.id], let connections else { return nil }
        #if arch(arm64)
        guard let proxy = proxies[sample.id], route.frame == sample.id, connections == Connection.current() else { return nil }
        return await writeProxy(proxy,.contrast,sample,percent)
        #else
        let start = revision
        let transfer = Brightness.PendingTransfer {
            Connection.current() == connections && Route.read(sample.id) == route
        }
        pending = transfer
        busy = true
        defer {
            pending = nil
            busy = false
            if rescanPending { Task { await refresh() } }
        }
        let result = await withTaskCancellationHandler {
            await sample.applyInBackground(percent,pending:transfer,feature:.contrast)
        } onCancel: { transfer.cancel() }
        guard revision == start, transfer.wanted(), case .verified(let actual) = result else { return nil }
        return actual
        #endif
    }

    @discardableResult
    fileprivate func write(_ p:Brightness,_ percent:Int) async -> Bool {
        #if arch(arm64)
        guard let proxy = proxies[p.id], ports.contains(p),
              let actual = await writeProxy(proxy,.brightness,p,percent),
              let index = ports.firstIndex(of:p) else { outcome = .unconfirmed; return false }
        ports[index] = actual
        outcome = .verified(actual)
        return true
        #else
        guard !Task.isCancelled, !busy, !scanning, snapshot == dim.desktops,
              let connections, connections == Connection.current(), label(p) != nil,
              let i = ports.firstIndex(of:p), let route = routes[p.id],
              Route.read(p.id) == route else { return false }
        let start = revision
        let transfer = Brightness.PendingTransfer {
            Connection.current() == connections && Route.read(p.id) == route
        }
        pending = transfer
        busy = true
        defer {
            pending = nil
            busy = false
            if worker == nil && rescanPending { Task { await refresh() } }
        }
        let result = await withTaskCancellationHandler {
            await p.applyInBackground(percent,pending:transfer)
        } onCancel: { transfer.cancel() }
        guard revision == start else { return false }
        guard snapshot == dim.desktops, Connection.current() == connections,
              Route.read(p.id) == route else {
            outcome = .unconfirmed
            ports = []
            bindings = [:]
            return false
        }
        outcome = result
        if case .verified(let actual) = result { ports[i] = actual; return true }
        ports = []
        bindings = [:]
        return false
        #endif
    }

    func label(_ p:Brightness) -> String? {
        guard let route = routes[p.id] else { return nil }
        let prefix = route.key.prefix(8)
        return routes.values.filter { $0.key.hasPrefix(prefix) }.count == 1 ? String(prefix) : nil
    }

    var adjusting: Bool { worker != nil }
}

struct BrightnessEdits {
    typealias Edit = (id:UInt32,value:DisplayLight.Value)
    var waiting = [Edit]()
    private var active: Edit?

    mutating func submit(_ id:UInt32,_ value:DisplayLight.Value) {
        if let index = waiting.firstIndex(where:{ $0.id == id }) {
            waiting[index].value = value
        } else {
            waiting.append((id,value))
        }
    }

    mutating func next() -> Edit? {
        guard active == nil, !waiting.isEmpty else { return nil }
        active = waiting.removeFirst()
        return active
    }

    mutating func finish() { active = nil }

    func target(_ id:UInt32) -> DisplayLight.Value? {
        if let queued = waiting.first(where:{ $0.id == id }) { return queued.value }
        return active?.id == id ? active?.value : nil
    }
}

// A hidden or miniaturized AppKit window may retain all its SwiftUI rows.
private struct LightVisibility: NSViewRepresentable {
    let screen: ScreenDimming.Desktop
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context:Context) -> Observer { Observer() }
    func updateNSView(_ view:Observer,context:Context) {
        view.screen = enabled ? screen : nil
        view.sync()
    }
    static func dismantleNSView(_ view:Observer,coordinator:()) { view.detach() }

    final class Observer:NSView {
        var screen: ScreenDimming.Desktop?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            let center = NotificationCenter.default
            center.addObserver(self,selector:#selector(sync),name:NSWindow.didChangeOcclusionStateNotification,object:window)
            center.addObserver(self,selector:#selector(sync),name:NSApplication.didBecomeActiveNotification,object:nil)
            center.addObserver(self,selector:#selector(sync),name:NSApplication.didResignActiveNotification,object:nil)
            sync()
        }
        @objc func sync() {
            let visible = NSApp.isActive && window?.occlusionState.contains(.visible) == true
            DisplayLight.shared.observe(self,screen:visible ? screen : nil)
        }
        func detach() {
            NotificationCenter.default.removeObserver(self)
            DisplayLight.shared.observe(self,screen:nil)
        }
    }
}

struct DimmingRow: View {
    @ObservedObject var state: ScreenDimming
    let screen: ScreenDimming.Desktop
    let lang: Lang
    var inline = false
    var compact = false
    @State private var showContrast = false
    @ObservedObject private var model = DisplayLight.shared
    var body: some View {
        let current = model.reading(screen.id)
        let pending = model.edits.target(screen.id)
        let shown = pending ?? current
        let channel = shown?.channel
        let title = screen.name + (screen.mirrored ? lang.t(" · 镜像组"," · Mirror group") : "")
        let source = channel == .ddc ? "DDC/CI" : channel == .system ? lang.t("系统","System") :
            channel == .software ? lang.t("软件调暗","Software dimming") :
            model.scanning ? lang.t("检测中","Scanning") : lang.t("待重检","Rescan")
        let slider = Slider(value:Binding(get:{ Double(shown?.percent ?? 0) },set:{ next in
            guard var target = shown else { return }
            target.percent = Int(next.rounded())
            model.change(target,on:screen)
        }),in:(channel == .software ? Double(ScreenDimming.minimum) : 0)...100,step:1)
          .accessibilityLabel(lang.t("亮度 ","Brightness ") + title)
          .disabled(current == nil || model.scanning || model.writeFailures[screen.id] != nil ||
                    (model.busy && !model.adjusting))
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                Image(systemName:"sun.max").foregroundStyle(.secondary)
                Text(inline ? lang.t("亮度","Brightness") : title).fontWeight(.medium).lineLimit(1)
                if inline { slider } else { Spacer(minLength:2) }
                if inline && channel == .ddc {
                    Button { showContrast = true } label: {
                        Label("DDC/CI",systemImage:"circle.lefthalf.filled").font(.caption)
                    }.buttonStyle(.link).fixedSize()
                        .accessibilityLabel(lang.t("查看和调整硬件对比度与色彩","Inspect and adjust hardware contrast and color"))
                        .help(lang.t("调节显示器对比度与色彩","Adjust display contrast and color"))
                        .disabled(model.adjusting || model.scanning)
                        .popover(isPresented:$showContrast) {
                            ContrastPanel(screen:screen,lang:lang)
                        }
                } else if inline && !screen.mirrored && channel != nil {
                    Button { showContrast = true } label: {
                        Label(source,systemImage:"paintpalette").font(.caption)
                    }.buttonStyle(.link).fixedSize()
                        .accessibilityLabel(lang.t("查看和调整此屏色彩","Inspect and adjust display color") + " " + title)
                        .help(lang.t("查看和调整此屏色彩","Inspect and adjust display color"))
                        .disabled(model.adjusting || model.scanning)
                        .popover(isPresented:$showContrast) {
                            #if XE_GUI && !XE_LIGHT_PROBE
                            VStack(alignment:.leading,spacing:10) {
                                DisplayColorPanel(displayID:screen.id,lang:lang)
                            }.padding(16).frame(width:340)
                            #endif
                        }
                } else {
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
                Text(shown.map { "\($0.percent)%" } ?? "—").monospacedDigit().frame(width:44,alignment:.trailing)
                if channel == .software && !compact {
                    Button(lang.t("还原","Reset")) { state.adjust(screen,100) }
                        .controlSize(.small).disabled(state.level(screen)==100)
                }
                if inline {
                    Button(lang.t("重检","Rescan")) { Task { await model.refresh() } }
                        .buttonStyle(.link).disabled(model.busy || model.scanning || model.adjusting)
                }
            }
            if !inline { slider }
            if pending != nil, let current {
                Text(lang.t("正在调整 · 上次读回 \(current.percent)%","Adjusting · Last readback \(current.percent)%"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let failure = model.writeFailures[screen.id], model.nativeFailure != screen.id {
                Text(failure.message(lang)).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if inline && channel == .ddc && model.lowContrast.contains(screen.id) {
                Text(lang.t("对比度很低，白色可能偏暗。可在 DDC/CI 中调整。",
                            "Low contrast may dim whites. Adjust it in DDC/CI."))
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            if inline && channel == .software {
                let reason = screen.mirrored ? lang.t("镜像组共用调光。","Dimming applies to the mirror group. ") :
                    model.scanning ? lang.t("正在检测硬件亮度。","Checking hardware brightness. ") :
                    !model.manual.isEmpty ? lang.t("DDC/CI 端口未能匹配此屏。","No DDC/CI port matched this display. ") :
                    lang.t("未读到此屏的硬件亮度。","Hardware brightness unavailable for this display. ")
                Text(reason + lang.t("100% 表示关闭软件调暗。仍嫌暗请用显示器按键提高背光。",
                                     "At 100% dimming is off. Use the monitor buttons to raise the backlight."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if model.nativeFailure == screen.id {
                Text(lang.t("系统亮度未能核实，请重新检测。","System brightness unverified. Rescan."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }.background(LightVisibility(screen:screen))
        .task(id:screen.generation) { await model.prepare() }
    }
}

#if XE_GUI && !XE_LIGHT_PROBE
private struct DisplayColorPanel: View {
    let displayID: CGDirectDisplayID
    let lang: Lang

    var body: some View {
        DisplayProfilesControl(displayID:displayID,lang:lang)
        DisplayHDRControl(displayID:displayID,lang:lang)
        DisplayColorControls(displayID:displayID,lang:lang)
    }
}
#endif

private struct ContrastPanel: View {
    let screen: ScreenDimming.Desktop
    let lang: Lang
    @State private var sample: Brightness?
    @State private var position = 0.0
    @State private var editing = false
    @Environment(\.isEnabled) private var enabled
    @State private var loading = true
    @State private var failed = false
    @State private var requested: Int?

    private func update(_ value:Brightness?) {
        sample = value
        position = Double(value?.sliderPosition ?? 0)
        loading = false
    }

    var body: some View {
        let t = lang.t
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label(t("硬件对比度","Monitor contrast"),systemImage:"circle.lefthalf.filled").fontWeight(.semibold)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                else if let sample { Text(sample.levelLabel).monospacedDigit() }
            }
            if let sample {
                let target = sample.sliderTarget(Int(position))
                Slider(value:$position,in:0...Double(sample.sliderMaximum),step:1,onEditingChanged:{ editing = $0 })
                    .accessibilityLabel(t("对比度","Contrast")).disabled(loading)
                if let requested, requested != sample.percent {
                    Text(t("目标 \(requested)%，显示器实际返回 \(sample.percent)%。",
                           "Requested \(requested)%. The monitor reports \(sample.percent)%."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if sample.percent < 20 {
                    Label(t("当前对比度很低，白色可能偏暗。","Very low contrast may dim whites."),systemImage:"exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text(t("此项单独写入显示器，不改变背光。",
                       "This adjusts the monitor separately from its backlight."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Text(t("目标","Target") + "  \(target?.percent ?? sample.percent)%").monospacedDigit()
                    Spacer()
                    Button(t("应用","Apply")) {
                        guard let target else { return }
                        loading = true
                        Task {
                            let light = DisplayLight.shared
                            var result = await light.setContrast(sample,percent:target.percent,on:screen)
                            requested = nil
                            // Some controllers round odd requests to the nearest even step.
                            // Confirm the actual stable value without retrying a write.
                            if result == nil, let first = await light.contrast(on:screen),
                               first.id == sample.id, first.maximum == sample.maximum,
                               first == (await light.contrast(on:screen)) {
                                requested = target.percent
                                result = first
                            }
                            failed = result == nil
                            update(result)
                        }
                    }.disabled(target == nil || loading)
                }
            } else if !loading {
                Text(failed ? t("未能核实更改，请重读并检查显示器菜单。","Change unverified. Read again or check the monitor menu.") :
                    t("未读到对比度，请检查显示器菜单。","Contrast unavailable. Check the monitor menu."))
                    .fixedSize(horizontal:false,vertical:true)
                Button(t("重新读取","Read again")) { loading = true; failed = false }
            }
            #if XE_GUI && !XE_LIGHT_PROBE
            Divider()
            DisplayColorPanel(displayID:screen.id,lang:lang)
            #endif
        }.padding(16).frame(width:340)
        .task(id:loading) {
            if loading {
                if sample == nil { update(await DisplayLight.shared.contrast(on:screen)) }
                return
            }
            while !Task.isCancelled, sample != nil {
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                guard enabled, NSApp.isActive, DisplayLight.shared.canObserve, !editing,
                      let old = sample, position == Double(old.sliderPosition),
                      let fresh = await DisplayLight.shared.contrast(on:screen), !loading,
                      !editing, sample == old, position == Double(old.sliderPosition), fresh != old else { continue }
                requested = nil
                update(fresh)
            }
        }
    }
}

struct DimmingControls: View {
    @ObservedObject var state: ScreenDimming
    let lang: Lang
    var compact = false
    @ObservedObject private var model = DisplayLight.shared
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if state.desktops.isEmpty { Text(lang.t("等待可用的桌面。","Waiting for an active desktop.")) }
            ForEach(state.desktops) { screen in
                DimmingRow(state:state,screen:screen,lang:lang,compact:compact).id(screen.generation)
            }
            if compact, let result = model.outcome {
                Text(result.message(lang)).font(.caption).foregroundStyle(.secondary)
            }
            if state.failed {
                Text(lang.t("未能显示调光层，请重新检查屏幕。","Couldn't show the dimming layer. Check your displays."))
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct DisplayLightDetails: View {
    let lang: Lang
    @ObservedObject private var model = DisplayLight.shared
    @ObservedObject private var dim = ScreenDimming.shared
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                if model.busy || model.scanning {
                    ProgressView().controlSize(.small)
                    Text(model.busy ? lang.t("正在核对亮度…","Verifying brightness…") :
                        lang.t("正在读取亮度…","Reading brightness…"))
                } else if let result = model.outcome { Text(result.message(lang)) }
                else if let fault = model.fault { Text(fault.summary(lang)).help(fault.help(lang)) }
                else if !model.ports.isEmpty { Text("DDC/CI · \(model.ports.count)") }
                Spacer()
                Button(lang.t("重新检测亮度","Rescan brightness")) { Task { await model.refresh() } }
                    .buttonStyle(.link).fixedSize()
                    .disabled(model.busy || model.scanning || model.adjusting)
                Divider().frame(height:12)
                Button(lang.t("系统显示器设置","System Display Settings")) {
                    if let url = URL(string:"x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(.link).fixedSize()
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,6)
            if !model.manual.isEmpty {
                Text(lang.t("以下端口未绑定屏幕，请先用显示器菜单核对读数。","Unbound ports. Check each reading against the monitor menu first."))
                    .font(.caption)
                ForEach(model.manual) { port in
                    ManualLight(port:port,lang:lang,model:model)
                }
            }
        }.task(id:dim.desktops.first?.generation) { await model.prepare() }
    }
}

private struct ManualLight: View {
    let port: Brightness
    let lang: Lang
    @ObservedObject var model: DisplayLight
    @State private var draft: Int?
    var body: some View {
        let target = draft.flatMap { port.sliderTarget($0) }
        let label = model.label(port)
        HStack {
            Text("DDC/CI " + (label ?? "—")).monospaced()
            Text(port.levelLabel).monospacedDigit()
            Slider(value:Binding(get:{ Double(draft ?? port.sliderPosition) },set:{ draft = Int($0.rounded()) }),
                   in:0...Double(port.sliderMaximum),step:1)
            Text((target ?? port).levelLabel).monospacedDigit()
            Button(lang.t("应用并读回","Apply & verify")) {
                if let target { Task { if !model.adjusting { await model.write(port,target.percent) } } }
                draft = nil
            }.disabled(target == nil)
        }.disabled(model.busy || model.scanning || model.adjusting || label == nil)
         .onChange(of:port) { _,_ in draft = nil }
    }
}
#endif
