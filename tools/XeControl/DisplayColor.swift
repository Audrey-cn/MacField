import SwiftUI
import ColorSync

struct DisplayColor {
    enum Calibration { case absent, present, unknown }
    let profile, space: String?
    let calibration: Calibration
    let current, potential: CGFloat
    let levels: Levels?

    // Do not trust absence in a damaged directory, even if ColorSync tolerates it.
    private static func inspect(_ data: Data) -> (String?, Calibration) {
        let valid = data.withUnsafeBytes { bytes -> Bool in
            func word(_ offset: Int) -> Int {
                Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            guard bytes.count >= 132, word(0) == bytes.count, word(36) == 0x61637370 else { return false }
            let count = word(128), end = 132 + 12 * count
            guard (1...4096).contains(count), end <= bytes.count else { return false }
            var tags = Set<Int>(), ranges = Set<Range<Int>>()
            for i in stride(from: 132, to: end, by: 12) {
                let start = word(i + 4), size = word(i + 8)
                guard tags.insert(word(i)).inserted, start >= end, start % 4 == 0,
                      size >= 8, start + size <= bytes.count else { return false }
                ranges.insert(start..<(start + size)) // Shared TRCs are legal.
            }
            var previous = end
            for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                guard range.lowerBound >= previous else { return false }
                previous = range.upperBound
            }
            return true
        }
        guard valid, let icc = ColorSyncProfileCreate(data as CFData, nil)?.takeRetainedValue(),
              ColorSyncProfileVerify(icc, nil, nil) else { return (nil, .unknown) }
        let name = ColorSyncProfileCopyDescriptionString(icc)?.takeRetainedValue() as String?
        return (name, ColorSyncProfileContainsTag(icc, "vcgt" as CFString) ? .present : .absent)
    }

    static func vcgt(_ data: Data) -> Calibration { inspect(data).1 }

    // WindowServer may supply an sRGB working space while ColorSync still
    // associates a calibrated wide-gamut profile with this physical panel.
    struct Profiles: Equatable {
        let active: Data
        let device: Data?

        init(active: Data, device: Data?) {
            self.active = active
            self.device = device
        }

        init(id: CGDirectDisplayID, active: Data) {
            let profile = ColorSyncProfileCreateWithDisplayID(id)?.takeRetainedValue()
            self.init(active: active, device: profile.flatMap {
                ColorSyncProfileCopyData($0, nil)?.takeRetainedValue() as Data?
            })
        }

        private static func same(_ a: Data, _ b: Data) -> Bool {
            // ColorSync can regenerate the same HDMI profile every few seconds.
            // Only the creation timestamp is volatile. Never ignore tag changes.
            a == b || (a.count >= 132 && a.count == b.count &&
                a.prefix(24) == b.prefix(24) && a.dropFirst(36) == b.dropFirst(36))
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard same(lhs.active, rhs.active) else { return false }
            switch (lhs.device, rhs.device) {
            case let (a?, b?): return same(a, b)
            case (nil, nil): return true
            default: return false
            }
        }

        var details: (name: String?, space: String?, calibration: Calibration) {
            let (space, a) = inspect(active)
            guard let device else { return (nil, space, .unknown) }
            let (name, b) = Self.same(active, device) ? (space, a) : inspect(device)
            let tag: Calibration = (a == .present || b == .present) ? .present :
                (a == .absent && b == .absent ? .absent : .unknown)
            return (name, space, tag)
        }
    }

    struct Levels {
        let peaks: [Float]
        let unequal: Bool
        init?(_ table: DisplayWhiteTable) {
            let channels = [table.red, table.green, table.blue]
            guard !table.red.isEmpty, channels.allSatisfy({ channel in
                channel.count == table.red.count && channel.allSatisfy { (0...1).contains($0) }
            }) else { return nil }
            peaks = channels.compactMap { $0.max() }
            unequal = table.red.indices.contains { i in
                let r = table.red[i], g = table.green[i], b = table.blue[i]
                return max(r, g, b) - min(r, g, b) > 1 / 1024
            }
        }
    }

    @MainActor static func read(_ id: CGDirectDisplayID) -> Self? {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return nil }
        let color = screen.colorSpace
        let pair = color?.iccProfileData.map { Profiles(id: id, active: $0).details }
        return Self(profile: pair?.name, space: pair?.space ?? color?.localizedName,
                    calibration: pair?.calibration ?? .unknown,
                    current: screen.maximumExtendedDynamicRangeColorComponentValue,
                    potential: screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                    levels: DisplayWhiteTable.read(id).flatMap(Levels.init))
    }

    func summary(_ lang: Lang) -> String {
        let t = lang.t
        let tag = switch calibration {
        case .absent: t("无", "absent")
        case .present: t("有", "present")
        case .unknown: t("未知", "unknown")
        }
        let active = space.flatMap { $0 == profile ? nil : t(" · 工作色彩空间 ", " · Working space ") + $0 } ?? ""
        let icc = "ICC " + (profile ?? "—") + active + " · vcgt " + tag
        let edr = current >= 1 && potential >= current && potential.isFinite
            ? t("EDR 当前 / 上限 ", "EDR now / max ") + String(format: "%.2f× / %.2f×", Double(current), Double(potential))
            : t("EDR 未知", "EDR unknown")
        guard let levels else { return icc + "\n" + edr + " · " + t("RGB 曲线未知", "RGB curves unavailable") }
        let peaks = levels.peaks.map { String(format: "%.1f%%", $0 * 100) }.joined(separator: " / ")
        // Per-channel LUTs alone cannot establish the physical white point or CCT.
        let difference = levels.unequal ? t(" · 通道曲线不同", " · Curves differ") : ""
        return icc + " · " + edr + "\n" + t("RGB 曲线峰值 ", "RGB curve peaks ") + peaks + difference
    }
}

@MainActor struct DisplayColorHelp: ViewModifier {
    let displayID: CGDirectDisplayID
    let lang: Lang
    let title: String
    @State private var color: DisplayColor?

    func body(content: Content) -> some View {
        let help = title + (color.map { "\n" + $0.summary(lang) } ?? "")
        content.help(Text(verbatim: help)).accessibilityHint(Text(verbatim: help))
            .onAppear { refresh() }
            .onChange(of: displayID) { refresh() }
            .onHover { if $0 { refresh() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .onReceive(DistributedNotificationCenter.default().publisher(for:
                Notification.Name("com.apple.ColorSync.DisplayProfileNotification"))) { _ in refresh() }
    }

    private func refresh() { color = DisplayColor.read(displayID) }
}
