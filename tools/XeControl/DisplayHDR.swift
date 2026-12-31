import CoreGraphics
import Foundation

// SkyLight reports the OS HDR mode. NSScreen EDR headroom can vary independently.
enum DisplayHDR: String, Sendable {
    case unknown, unsupported, sdr, hdr

    private typealias Query = @convention(c) (UInt32) -> UInt8
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
                                  RTLD_LAZY | RTLD_LOCAL) else { return nil }
        return dlsym(handle, name)
    }
    private static let supports = symbol("SLSDisplaySupportsHDRMode").map { unsafeBitCast($0, to: Query.self) }
    private static let enabled = symbol("SLSDisplayIsHDRModeEnabled").map { unsafeBitCast($0, to: Query.self) }

    static func decode(supported: UInt8?, enabled: UInt8?) -> Self {
        switch (supported, enabled) {
        case (0, 0), (0, nil): .unsupported
        case (1, 0): .sdr
        case (1, 1): .hdr
        default: .unknown
        }
    }

    static func read(_ id: CGDirectDisplayID) -> Self {
        guard id != 0, CGDisplayIsOnline(id) != 0, CGDisplayIsActive(id) != 0 else { return .unknown }
        return decode(supported: supports?(id), enabled: enabled?(id))
    }

    var inverse: Self? {
        switch self {
        case .hdr: .sdr
        case .sdr: .hdr
        default: nil
        }
    }

    #if XE_GUI
    // Both ABIs pass the ID, 0/1 and two zero registers. Status 0 only
    // means acceptance. Always read the mode again before confirming.
    fileprivate typealias Change = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> Int32
    fileprivate static let change = symbol("SLSDisplaySetHDRModeEnabled").map { unsafeBitCast($0, to: Change.self) }
    #endif
}

#if XE_GUI
import SwiftUI

@MainActor struct DisplayHDRControl: View {
    let displayID: CGDirectDisplayID
    let lang: Lang
    @ObservedObject private var preview = DisplayPreview.shared
    @ObservedObject private var white = WhitePointState.shared
    @State private var mode = DisplayHDR.unknown
    @State private var panel: VolumeDisplay?

    private static func physical(_ id: UInt32) -> VolumeDisplay? {
        guard let outputs = DisplayResolution.online(),
              let output = outputs.first(where: { $0.id == id }), output.mode != nil,
              output.role(in: outputs) == .independent else { return nil }
        return VolumeDisplay.current(id)
    }

    private func refresh() {
        mode = DisplayHDR.read(displayID)
        panel = mode.inverse == nil ? nil : Self.physical(displayID)
    }

    // Mode changes can tear down the popover. Own confirmation and rollback
    // on the modal stack, independently of the original SwiftUI row.
    private func confirm(_ target: DisplayHDR) -> Bool {
        let alert = NSAlert()
        alert.messageText = lang.t("保留新的显示模式？", "Keep the new display mode?")
        alert.informativeText = lang.t("15 秒内未确认会尝试恢复。", "Reverts after 15 seconds unless confirmed.")
        alert.addButton(withTitle: lang.t("恢复", "Revert"))
        alert.addButton(withTitle: lang.t("保留", "Keep") + " " + target.rawValue.uppercased())
        let timeout = Timer(fire: Date(timeIntervalSinceNow: 15), interval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow === alert.window { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer { timeout.invalidate() }
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func toggle(_ expected: VolumeDisplay, from original: DisplayHDR) -> Bool {
        let id = expected.id
        let backend = DisplayPreview.Backend.live
        guard !preview.blocked, let change = DisplayHDR.change, let target = original.inverse,
              let reports = backend.restartReports() else { return false }
        func safe() -> Bool {
            !backend.recovering() && backend.restartReports() == reports &&
                !white.isWarm(id) && Self.physical(id) == expected
        }
        guard safe(), DisplayHDR.read(id) == original else { return false }
        preview.sceneActive = true
        defer { preview.sceneActive = false }
        let result = change(id, target == .hdr ? 1 : 0, 0, 0)
        guard backend.restartReports() == reports, !backend.recovering(), result == 0 else { return false }
        let keep = confirm(target)
        guard safe() else { return false }
        let current = DisplayHDR.read(id)
        guard current == target else { return !keep && current == original }
        if keep { return true }
        let restored = change(id, original == .hdr ? 1 : 0, 0, 0)
        return safe() && restored == 0 && DisplayHDR.read(id) == original
    }

    var body: some View {
        let t = lang.t
        HStack {
            switch mode {
            case .unknown: Text(t("HDR 状态未知", "HDR status unknown"))
            case .unsupported:
                Text(CGDisplayIsBuiltin(displayID) != 0
                     ? t("动态范围由系统管理", "System-managed dynamic range")
                     : t("此连接未提供 HDR 切换", "HDR switching unavailable on this connection"))
            case .sdr, .hdr: Text(mode == .hdr ? "HDR" : t("SDR · 支持 HDR", "SDR · HDR available"))
            }
            Spacer()
            if let panel, panel.id == displayID, DisplayHDR.change != nil {
                Button(mode == .hdr ? t("切换到 SDR", "Switch to SDR") : t("切换到 HDR", "Switch to HDR")) {
                    if !toggle(panel, from: mode) {
                        let alert = NSAlert()
                        alert.messageText = t("未确认切换结果，请核对系统显示器设置。", "Check the current mode in Display Settings.")
                        alert.runModal()
                    }
                    refresh()
                }.disabled(preview.blocked || white.isWarm(displayID))
                    .help(white.isWarm(displayID) ? t("请先恢复白点", "Restore white point first") :
                            t("屏幕可能短暂变黑。15 秒内未确认会尝试恢复。", "The display may go blank. Confirm within 15 seconds."))
            }
        }
        .controlSize(.small).font(.caption)
        .onAppear { refresh() }
        .onChange(of: displayID) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
    }
}
#endif
