import ColorSync
import CoreGraphics
import Foundation

@MainActor
enum DisplayLayout {
    struct Member: Codable, Equatable, Sendable {
        let key: String
        let x, y, width, height, milliHz, pixelWidth, pixelHeight: Int

        // Only needed when the driver exposes multiple safe timings with
        // otherwise identical dimensions and rate. Never guess after an ID change.
        var timing: Int32? = nil
        var primary: Bool { x == 0 && y == 0 }

        func matches(_ record: DisplayResolution.Record) -> Bool {
            (timing == nil || timing == record.mode) && record.safe && record.size.width == width && record.size.height == height &&
                record.pixels.width == pixelWidth && record.pixels.height == pixelHeight &&
                record.milliHz == milliHz
        }

        // CG can list the same mode more than once. Never pick arbitrarily
        // between different timings that happen to share the same label.
        func modeIndex(in records: [DisplayResolution.Record]) -> Int? {
            let indices = records.indices.filter { matches(records[$0]) }
            guard let first = indices.first,
                  indices.allSatisfy({ records[$0].mode == records[first].mode }) else { return nil }
            return first
        }
    }

    struct Snapshot: Codable, Equatable, Sendable {
        var members: [Member]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.members.sorted { $0.key < $1.key } == rhs.members.sorted { $0.key < $1.key }
        }

        var valid: Bool { connected(including: nil) }

        // A temporary LAN output can sit between two physical panels. Use
        // its bounds only when checking the live attach, never saved scenes.
        func connected(including desktop: CGRect?) -> Bool {
            guard (1...128).contains(members.count),
                  Set(members.map(\.key)).count == members.count,
                  members.filter(\.primary).count == 1 else { return false }
            var frames = [CGRect]()
            for m in members {
                guard !m.key.isEmpty, Int32(exactly: m.x) != nil, Int32(exactly: m.y) != nil,
                      [m.width,m.height,m.pixelWidth,m.pixelHeight].allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }),
                      m.milliHz >= 0 else { return false }
                let frame = CGRect(x: m.x, y: m.y, width: m.width, height: m.height)
                guard !frames.contains(where: { !$0.intersection(frame).isEmpty }) else { return false }
                frames.append(frame)
            }
            if let desktop {
                guard !desktop.isEmpty, !desktop.isInfinite,
                      !frames.contains(where: { !$0.intersection(desktop).isEmpty }) else { return false }
                frames.append(desktop)
            }
            // WindowServer moves disconnected screens automatically. Reject
            // gaps before submitting, including in an edited saved scene.
            var connected = [frames.removeFirst()]
            while let i = frames.firstIndex(where: { frame in
                connected.contains { !$0.intersection(frame).isNull }
            }) {
                connected.append(frames.remove(at: i))
            }
            return frames.isEmpty
        }

        func desktopOrigin(for frame: CGRect) -> CGPoint? {
            guard valid else { return nil }
            if connected(including: frame) { return frame.origin }
            guard let edge = members.max(by: { $0.x + $0.width < $1.x + $1.width }) else { return nil }
            let origin = CGPoint(x:edge.x + edge.width, y:edge.y)
            guard Int32(exactly:origin.x) != nil,
                  connected(including:CGRect(origin:origin,size:frame.size)) else { return nil }
            return origin
        }

        func accepts(_ current: Snapshot, confirming target: Snapshot, permanent: Bool) -> Bool {
            current == (permanent ? target : self)
        }
    }

    // Saved scenes use stable panel keys. A running transaction additionally
    // owns the current assignment of those keys to WindowServer display IDs.
    struct State: Equatable {
        let layout: Snapshot
        let ids: [String: CGDirectDisplayID]

        enum Readback { case waiting, arrived, changed }
        func readback(_ current: State?, from previous: Snapshot) -> Readback {
            guard let current else { return .waiting }
            guard current.ids == ids else { return .changed }
            if current.layout == layout { return .arrived }
            return current.layout == previous ? .waiting : .changed
        }
    }

    private struct Panel {
        let screen: DisplayResolution.ScreenListing
        var id: CGDirectDisplayID { screen.id }
        let records: [DisplayResolution.Record]
        let current: Int
    }

    private struct Inventory {
        let snapshot: Snapshot
        let panels: [String: Panel]
        let desktop: CGDirectDisplayID?
        let frame: CGRect?
        var state: State { State(layout: snapshot, ids: panels.mapValues(\.id)) }

        @MainActor func modes(for target: Snapshot) -> [String: DisplayResolution.Record]? {
            guard target.valid, target.members.count == panels.count else { return nil }
            var result = [String: DisplayResolution.Record]()
            for m in target.members {
                guard let panel = panels[m.key] else { return nil }
                // Some Intel drivers publish duplicate safe timings at the same
                // rate. Retaining the live mode requires no timing selection.
                if !panel.records.isEmpty, m.matches(panel.records[panel.current]) {
                    result[m.key] = panel.records[panel.current]
                    continue
                }
                guard let index = m.modeIndex(in: panel.records),
                      let old = snapshot.members.first(where: { $0.key == m.key }),
                      old.modeIndex(in: panel.records) != nil else { return nil }
                result[m.key] = panel.records[index]
            }
            return result
        }
    }


    private static func inventory(attaching desktop: CGDirectDisplayID? = nil) -> Inventory? {
        if let desktop {
            guard DisplayResolution.isLANDesktop(desktop), CGDisplayIsActive(desktop) != 0,
                  CGDisplayIsMain(desktop) == 0, CGDisplayIsInMirrorSet(desktop) == 0 else { return nil }
        }
        let frame = desktop.map { CGDisplayBounds($0) }
        let inventory = DisplayResolution.inventory()
        let screens = inventory.map(\.screen)
        var members = [Member]()
        var panels = [String: Panel]()
        for (s, records) in inventory {
            let id = s.id
            guard s.role == .independent, !s.mirrored,
                  CGDisplayRotation(id) == 0, let current = s.current, current.safe,
                  let key = DisplayResolution.panelKey(s, in: screens), panels[key] == nil else { return nil }
            let bounds = CGDisplayBounds(id)
            guard let x = Int(exactly: bounds.origin.x), let y = Int(exactly: bounds.origin.y),
                  bounds.size == CGSize(width: current.width, height: current.height) else { return nil }
            var m = Member(key: key, x: x, y: y, width: current.width, height: current.height,
                           milliHz: current.milliHz, pixelWidth: current.pixelWidth, pixelHeight: current.pixelHeight)
            guard m.primary == (id == CGMainDisplayID()), let index = records.firstIndex(where: { m.matches($0) && $0.mode == current.modeID }) else { return nil }
            if m.modeIndex(in:records) == nil { m.timing = current.modeID }
            members.append(m)
            panels[key] = Panel(screen:s, records:records, current:index)
        }
        let snapshot = Snapshot(members: members.sorted { $0.key < $1.key })
        guard snapshot.connected(including:frame) else { return nil }
        return Inventory(snapshot:snapshot, panels:panels, desktop:desktop, frame:frame)
    }

    static func state() -> State? { inventory()?.state }

    static func state(attaching desktop: CGDirectDisplayID) -> State? {
        inventory(attaching:desktop)?.state
    }

    static func capture() -> Snapshot? { inventory()?.snapshot }

    static func resolve(_ target: Snapshot) -> [String: CGDirectDisplayID]? {
        guard let live = inventory(), live.modes(for: target) != nil else { return nil }
        return live.panels.mapValues(\.id)
    }

    private static func commit(_ target: Snapshot, from live: Inventory, permanent: Bool) -> Bool {
        guard live.panels.values.allSatisfy({ CGDisplayIsAsleep($0.id) == 0 }),
              let modes = live.modes(for: target) else { return false }
        var ref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&ref) == .success, let config = ref else { return false }
        var submitted = false
        defer { if !submitted { CGCancelDisplayConfiguration(config) } }
        var changes = [DisplayResolution.ModeChoice]()
        for m in target.members {
            guard let panel = live.panels[m.key], let record = modes[m.key] else { return false }
            if !permanent, let old = live.snapshot.members.first(where: { $0.key == m.key }),
               old.matches(record) { continue }
            changes.append(DisplayResolution.modeChoice(record, on:panel.id, native:panel.screen.native,
                                                        reference:panel.screen.reference))
        }
        guard let outputs = DisplayResolution.online(),
              case .success = DisplayResolution.stage(changes, outputs:outputs, in:config) else { return false }
        if let desktop = live.desktop, let frame = live.frame {
            guard !permanent, let origin = target.desktopOrigin(for:frame),
                  let x = Int32(exactly:origin.x), let y = Int32(exactly:origin.y),
                  CGConfigureDisplayOrigin(config,desktop,x,y) == .success else { return false }
        }
        // Set the menu-bar display last, after moving the previous primary.
        for m in target.members.sorted(by: { !$0.primary && $1.primary }) {
            guard let panel = live.panels[m.key],
                  CGConfigureDisplayOrigin(config, panel.id, Int32(m.x), Int32(m.y)) == .success else { return false }
        }
        guard let check = inventory(attaching:live.desktop), check.state == live.state,
              check.frame == live.frame, check.panels.values.allSatisfy({ CGDisplayIsAsleep($0.id) == 0 }) else { return false }
        submitted = true
        let option: CGConfigureOption = permanent ? .permanently : .forSession
        return CGCompleteDisplayConfiguration(config, option) == .success
    }

    // A successful CG submission can precede WindowServer readback. Only
    // wait for the submitted transition, never re-submit over a third layout.
    private static func settled(_ expected: State, from previous: Snapshot) async -> Bool {
        for _ in 0..<40 {
            switch expected.readback(state(), from: previous) {
            case .arrived: return true
            case .changed: return false
            case .waiting:
                if Task.isCancelled {
                    await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
                } else {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        return state() == expected
    }

    static func apply(_ target: Snapshot, from baseline: Snapshot, permanent: Bool,
                      ids: [String: CGDirectDisplayID]? = nil,
                      ownsPreview: () -> Bool = { true }) async -> Bool {
        guard let live = inventory(), ids == nil || live.state.ids == ids,
              live.modes(for: baseline) != nil,
              baseline.accepts(live.snapshot, confirming: target, permanent: permanent) else { return false }
        if baseline == target { return !Task.isCancelled }
        let expected = State(layout: target, ids: live.state.ids)
        let committed = !Task.isCancelled && commit(target, from: live, permanent: permanent)
        if committed, await settled(expected, from: live.snapshot), !Task.isCancelled { return true }
        // A failed Keep still owns the session preview, but only compensate
        // permanently when CG accepted the permanent configuration.
        if (committed || permanent) && ownsPreview() {
            _ = await restore(baseline, replacing: target, ids: expected.ids, permanent: permanent && committed)
        }
        return false
    }

    static func restore(_ baseline: Snapshot, replacing target: Snapshot,
                        ids: [String: CGDirectDisplayID], permanent: Bool = false,
                        attaching desktop: CGDirectDisplayID? = nil) async -> Bool {
        guard let live = inventory(attaching:desktop), live.state.ids == ids else { return false }
        if live.snapshot == baseline { return true }
        guard live.snapshot == target, commit(baseline, from: live, permanent: permanent) else { return false }
        return await settled(State(layout: baseline, ids: ids), from: target)
    }

    static func restoreNow(_ baseline: Snapshot, replacing target: Snapshot) -> Bool {
        guard let live = inventory() else { return false }
        if live.snapshot == baseline { return true }
        guard live.snapshot == target, commit(baseline, from: live, permanent: false) else { return false }
        return state() == State(layout: baseline, ids: live.state.ids)
    }
}

// A cable remains connected in either mode. Keep the extended arrangement
// in memory only, and restore it only for the exact same physical outputs.
@MainActor enum WiredDisplay {
    struct Panel: Identifiable, Equatable {
        let id: CGDirectDisplayID
        let uuid: UUID
        let main: CGDirectDisplayID
        let mirrored: Bool
        let width: Int
        let height: Int
    }
    private static var saved: DisplayLayout.State?
    static func panels() -> [Panel] {
        guard let outputs = DisplayResolution.online() else { return [] }
        let main = CGMainDisplayID()
        return outputs.compactMap { item in
            let id = item.id
            guard id != main, !DisplayResolution.isLANDesktop(id),
                  let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(), let identity = UUID(uuidString:CFUUIDCreateString(nil,uuid) as String),
                  item.role(in:outputs) == .independent || item.source == main else { return nil }
            return Panel(id:id,uuid:identity,
                         main:main,mirrored:item.source == main,
                         width:item.mode?.size.width ?? 0,height:item.mode?.size.height ?? 0)
        }
    }

    static func change(_ panel: Panel, mirror: Bool) async -> Bool {
        guard panel.mirrored != mirror, panels().contains(panel),
              CGDisplayIsInMirrorSet(panel.main) == 0 || !mirror ||
                CGDisplayMirrorsDisplay(panel.main) == 0 else { return false }
        if mirror { saved = DisplayLayout.state() }
        var ref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&ref) == .success, let config = ref else { return false }
        guard CGConfigureDisplayMirrorOfDisplay(config,panel.id,mirror ? panel.main : kCGNullDirectDisplay) == .success,
              CGDisplayIsAsleep(panel.main) == 0, CGDisplayIsAsleep(panel.id) == 0, panels().contains(panel) else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        guard CGCompleteDisplayConfiguration(config,.forSession) == .success else { return false }
        for _ in 0..<25 {
            try? await Task.sleep(for:.milliseconds(120))
            guard let found = panels().first(where: { $0.uuid == panel.uuid && $0.id == panel.id && $0.main == panel.main }),
                  found.mirrored == mirror else { continue }
            guard !mirror, let prior = saved else { return true }
            guard let live = DisplayLayout.state() else { continue }
            saved = nil
            guard prior.ids == live.ids else { return true }
            return await DisplayLayout.restore(prior.layout, replacing:live.layout, ids:prior.ids)
        }
        return false
    }
}
