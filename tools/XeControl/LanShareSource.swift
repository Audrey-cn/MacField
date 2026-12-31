#if XE_GUI
import AppKit
import ScreenCaptureKit

@MainActor enum LanShareSource {
    case screen
    case window(CGWindowID, NSRunningApplication)
    case region(Primary, CGRect)

    struct Primary: Equatable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let scale, rotation: CGFloat

        @MainActor static func current() -> Primary? {
            let id = CGMainDisplayID()
            guard let screen = NSScreen.screens.first,
                  screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 == id,
                  screen.frame.size == CGDisplayBounds(id).size else { return nil }
            return Primary(id: id, frame: screen.frame, scale: screen.backingScaleFactor,
                           rotation: CGDisplayRotation(id))
        }
    }

    var scoped: Bool {
        if case .screen = self { return false }
        return true
    }

    func label(chinese: Bool) -> String {
        switch self {
        case .screen: return chinese ? "整个屏幕" : "Entire screen"
        case .window: return chinese ? "单个窗口" : "One window"
        case .region: return chinese ? "主屏区域" : "Screen region"
        }
    }

    var valid: Bool {
        switch self {
        case .screen: return true
        case let .region(primary, rect):
            return primary == Primary.current() && Self.crop(rect, within: primary.frame.size) == rect
        case let .window(id, app):
            guard !app.isTerminated, app.processIdentifier != getpid(),
                  let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
                  let row = rows.first else { return false }
            return Self.matches(row, id: id, pid: app.processIdentifier)
        }
    }

    static func matches(_ row: [String: Any], id: CGWindowID, pid: pid_t) -> Bool {
        row[kCGWindowNumber as String] as? CGWindowID == id &&
        row[kCGWindowOwnerPID as String] as? pid_t == pid &&
        row[kCGWindowLayer as String] as? Int == 0 &&
        row[kCGWindowIsOnscreen as String] as? Bool == true &&
        (row[kCGWindowAlpha as String] as? Double ?? 0) > 0
    }

    private static func owner(_ window: SCWindow) -> NSRunningApplication? {
        guard window.isOnScreen, window.isActive, window.windowLayer == 0,
              window.frame.width >= 64, window.frame.height >= 64,
              let pid = window.owningApplication?.processID, pid > 0, pid != getpid(),
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.activationPolicy == .regular else { return nil }
        return app
    }

    static func pickWindow(chinese: Bool) async throws -> Self? {
        guard CGPreflightScreenCaptureAccess() else { throw CocoaError(.fileReadNoPermission) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 410, height: 26))
        menu.autoenablesItems = false
        var choices: [Self] = []
        for window in content.windows {
            guard let app = owner(window), let name = window.owningApplication?.applicationName else { continue }
            // Only this local menu sees titles. Keep duplicate titles as separate choices.
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = title.isEmpty ? (chinese ? "无标题" : "Untitled") : title
            menu.menu?.addItem(NSMenuItem(title: "\(choices.count + 1). \(name) — \(text)", action: nil, keyEquivalent: ""))
            choices.append(.window(window.windowID, app))
        }
        guard !choices.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        menu.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = chinese ? "选择要共享的窗口" : "Choose a window to share"
        alert.informativeText = chinese ? "窗口关闭或最小化时停止共享。" : "Sharing stops if you close or minimize the window."
        alert.accessoryView = menu
        alert.addButton(withTitle: chinese ? "选择" : "Select")
        alert.addButton(withTitle: chinese ? "取消" : "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn, choices.indices.contains(menu.indexOfSelectedItem)
        else { return nil }
        try Task.checkCancellation()
        let choice = choices[menu.indexOfSelectedItem]
        guard CGPreflightScreenCaptureAccess() else { throw CocoaError(.fileReadNoPermission) }
        guard choice.valid else { throw CocoaError(.fileNoSuchFile) }
        return choice
    }

    static func pickRegion(chinese: Bool) async throws -> Self? {
        guard CGPreflightScreenCaptureAccess() else { throw CocoaError(.fileReadNoPermission) }
        guard let primary = Primary.current() else { throw CocoaError(.fileNoSuchFile) }
        try Task.checkCancellation()
        let panel = RegionPanel(contentRect: primary.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = false
        let view = RegionView(frame: CGRect(origin: .zero, size: primary.frame.size))
        view.hint = chinese ? "拖动框选共享区域（至少 64 × 64）· Esc 取消" : "Drag to select at least 64 × 64 points · Esc to cancel"
        panel.contentView = view
        panel.setFrame(primary.frame, display: true)
        let center = NotificationCenter.default
        center.addObserver(panel, selector: #selector(RegionPanel.cancelSelection),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(panel, selector: #selector(RegionPanel.cancelSelection),
                           name: NSApplication.didResignActiveNotification, object: nil)
        defer {
            center.removeObserver(panel, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            center.removeObserver(panel, name: NSApplication.didResignActiveNotification, object: nil)
            panel.orderOut(nil)
        }
        panel.makeKeyAndOrderFront(nil)
        guard panel.frame == primary.frame, NSApp.runModal(for: panel) == .OK,
              let rect = view.selection else { return nil }
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw CocoaError(.fileReadNoPermission) }
        let choice = Self.region(primary, rect)
        guard panel.frame == primary.frame, choice.valid else { throw CocoaError(.fileNoSuchFile) }
        return choice
    }

    // RegionView and ScreenCaptureKit both use top-left logical points. Round inward.
    static func crop(_ rect: CGRect, within size: CGSize) -> CGRect? {
        let clipped = rect.standardized.intersection(CGRect(origin: .zero, size: size))
        guard !clipped.isEmpty else { return nil }
        let x = ceil(clipped.minX), y = ceil(clipped.minY)
        let w = floor(clipped.maxX) - x, h = floor(clipped.maxY) - y
        guard w >= 64, h >= 64 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func encodedSize(_ size: CGSize, scale: CGFloat) throws -> (Int, Int) {
        let edge = max(size.width, size.height)
        guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0,
              scale.isFinite, scale > 0 else { throw CocoaError(.fileNoSuchFile) }
        let factor = min(scale, 2560 / edge)
        let width = Int(min(2560, size.width * factor)) & ~1
        let height = Int(min(2560, size.height * factor)) & ~1
        guard min(width, height) >= 16 else { throw CocoaError(.fileNoSuchFile) }
        return (width, height)
    }

    func prepare(content: SCShareableContent, display: SCDisplay,
                 config: SCStreamConfiguration) throws -> SCContentFilter {
        guard valid else { throw CocoaError(.fileNoSuchFile) }
        let filter: SCContentFilter
        let size: CGSize
        switch self {
        case .screen:
            return SCContentFilter(display: display, excludingWindows: [])
        case let .window(id, app):
            guard let target = content.windows.first(where: { $0.windowID == id }),
                  Self.owner(target) == app else { throw CocoaError(.fileNoSuchFile) }
            filter = SCContentFilter(desktopIndependentWindow: target)
            config.ignoreShadowsSingleWindow = true
            if #available(macOS 14.2, *) { config.includeChildWindows = false }
            size = target.frame.size
        case let .region(primary, rect):
            guard display.displayID == primary.id, display.frame.size == primary.frame.size
            else { throw CocoaError(.fileNoSuchFile) }
            config.sourceRect = rect
            filter = SCContentFilter(display: display, excludingWindows: [])
            size = rect.size
        }
        (config.width, config.height) = try Self.encodedSize(size, scale: CGFloat(filter.pointPixelScale))
        return filter
    }
}

private final class RegionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    @objc func cancelSelection(_ notification: Notification) { cancelOperation(nil) }
    override func cancelOperation(_ sender: Any?) {
        if NSApp.modalWindow === self { NSApp.stopModal(withCode: .cancel) }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }
}

private final class RegionView: NSView {
    override var isFlipped: Bool { true }
    var hint = ""
    private var start: CGPoint?
    private(set) var selection: CGRect?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = nil
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = LanShareSource.crop(CGRect(x: start.x, y: start.y,
            width: end.x - start.x, height: end.y - start.y), within: bounds.size)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        if selection != nil { NSApp.stopModal(withCode: .OK) }
        else { NSSound.beep() }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        bounds.fill(using: .copy)
        if let selection {
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection).stroke()
        } else {
            let text = NSAttributedString(string: hint, attributes: [.foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold)])
            text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: bounds.midY))
        }
    }
}
#endif
