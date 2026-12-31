import AppKit

/// Reuse the decoder's window and display layer across Space transitions.
@MainActor final class LanViewerModes: NSObject {
    private enum Mode: String { case window, pip, full }
    private weak var window: NSWindow?
    private let key: String
    private let defaults = UserDefaults.standard
    private let initialFrame: NSRect
    private var current: Mode = .window
    private var afterExit: Mode = .window
    private var transitioning = false
    private var pinned: Bool { defaults.bool(forKey: key + ".pinned") }
    var isPictureInPicture: Bool { current == .pip && !transitioning }

    init(window: NSWindow, mode: String) {
        self.window = window
        initialFrame = window.frame
        key = "xe.lan.viewer.\(mode)"
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(changed(_:)), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(changed(_:)),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func present() {
        guard let window else { return }
        let start = defaults.string(forKey: key).flatMap(Mode.init) ?? .full
        apply(start == .pip ? .pip : .window, remember: false)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if start == .full {
            // Wait for the active Space and LAN's NSWindowDelegate assignment.
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, window.isVisible, current == .window,
                      !window.styleMask.contains(.fullScreen) else { return }
                toggleFullScreen()
            }
        }
    }

    func append(to menu: NSMenu, chinese: Bool) {
        let full = current == .full
        let title = chinese ? (full ? "退出全屏" : "进入全屏") : (full ? "Exit Full Screen" : "Enter Full Screen")
        menu.addItem(withTitle: title, action: #selector(toggleFullScreen), keyEquivalent: "").target = self
        let pip = chinese ? (isPictureInPicture ? "退出画中画" : "画中画")
                          : (isPictureInPicture ? "Exit Picture in Picture" : "Picture in Picture")
        menu.addItem(withTitle: pip, action: #selector(togglePicture), keyEquivalent: "").target = self
        if current == .window {
            let item = menu.addItem(withTitle: chinese ? "窗口置顶" : "Always on Top",
                                    action: #selector(togglePin), keyEquivalent: "")
            item.target = self
            item.state = pinned ? .on : .off
        }
        menu.addItem(.separator())
    }

    @objc private func togglePin() {
        guard current == .window, !transitioning else { return }
        defaults.set(!pinned, forKey: key + ".pinned")
        window?.level = pinned ? .floating : .normal
    }

    @objc private func togglePicture() {
        guard !transitioning else { return }
        if current == .full {
            afterExit = .pip
            window?.toggleFullScreen(nil)
        } else {
            saveFrame()
            apply(current == .pip ? .window : .pip)
        }
    }

    @objc func toggleFullScreen() {
        guard let window, !transitioning else { return }
        afterExit = .window
        if current == .pip {
            saveFrame()
            apply(.window, remember: false)
        }
        window.toggleFullScreen(nil)
    }

    @objc private func changed(_ note: Notification) {
        guard let window else { return }
        switch note.name {
        case NSWindow.willCloseNotification:
            saveFrame()
            NotificationCenter.default.removeObserver(self)
            self.window = nil
        case NSWindow.willEnterFullScreenNotification:
            saveFrame()
            transitioning = true
            window.level = .normal
        case NSWindow.didEnterFullScreenNotification:
            current = .full
            defaults.set(current.rawValue, forKey: key)
            transitioning = false
        case NSWindow.willExitFullScreenNotification:
            transitioning = true
        case NSWindow.didExitFullScreenNotification:
            // LAN restores the title bar in its delegate callback on this same notification.
            Task { @MainActor [weak self] in
                guard let self, !window.styleMask.contains(.fullScreen) else { return }
                apply(afterExit)
                afterExit = .window
            }
        case NSApplication.didChangeScreenParametersNotification:
            guard current != .full, !transitioning else { return }
            let frame = fitted(window.frame)
            if frame != window.frame { window.setFrame(frame, display: true) }
        default:
            if window.isVisible { saveFrame() }
        }
    }

    func fullScreenFailed(_ sender: NSWindow) {
        guard sender === window else { return }
        transitioning = false
        afterExit = .window
        if !sender.styleMask.contains(.fullScreen) {
            apply(defaults.string(forKey: key) == Mode.pip.rawValue ? .pip : .window)
        }
    }

    private func saveFrame() {
        guard let window, current != .full, !transitioning, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen) else { return }
        defaults.set(NSStringFromRect(window.frame), forKey: key + "." + current.rawValue)
    }

    private func apply(_ mode: Mode, remember: Bool = true) {
        guard let window else { return }
        transitioning = true
        let pip = mode == .pip
        window.collectionBehavior = pip ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenPrimary]
        window.level = pip || pinned ? .floating : .normal
        window.titleVisibility = pip ? .hidden : .visible
        window.titlebarAppearsTransparent = pip
        if pip { window.styleMask.insert(.fullSizeContentView) }
        else { window.styleMask.remove(.fullSizeContentView) }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = pip
        }
        window.minSize = NSSize(width: 192, height: 108)
        var frame = initialFrame
        if pip, let screen = window.screen ?? NSScreen.main {
            let area = screen.visibleFrame
            let width = min(480, max(288, (area.width / 4).rounded()))
            frame = NSRect(x: area.maxX - width - 20, y: area.minY + 20,
                           width: width, height: (width * 9 / 16).rounded())
        }
        if let saved = defaults.string(forKey: key + "." + mode.rawValue) {
            let rect = NSRectFromString(saved)
            if rect.width > 0 && rect.height > 0 { frame = rect }
        }
        window.setFrame(fitted(frame), display: true)
        current = mode
        transitioning = false
        if remember { defaults.set(mode.rawValue, forKey: key) }
        saveFrame()
    }

    private func fitted(_ frame: NSRect) -> NSRect {
        Self.fit(frame, screens: NSScreen.screens.map(\.visibleFrame),
                 fallback: (window?.screen ?? NSScreen.main)?.visibleFrame ?? initialFrame)
    }

    /// Screen origins may be negative. Prefer the largest overlap, then the current display.
    static func fit(_ frame: NSRect, screens: [NSRect], fallback: NSRect) -> NSRect {
        var area = fallback
        var best: CGFloat = 0
        for screen in screens {
            let overlap = screen.intersection(frame)
            let size = overlap.width * overlap.height
            if size > best { area = screen; best = size }
        }
        let width = min(area.width, max(192, frame.width))
        let height = min(area.height, max(108, frame.height))
        return NSRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                      y: min(max(frame.minY, area.minY), area.maxY - height), width: width, height: height)
    }
}
