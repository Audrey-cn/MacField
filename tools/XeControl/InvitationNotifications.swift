import AppKit
import Combine
import UserNotifications

@MainActor
final class InvitationNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = InvitationNotifications()
    static let responseSeconds = 90
    private var hasDockBadge = false
    enum Status { case checking, undetermined, requesting, enabled, denied, unavailable }
    @Published private(set) var status: Status = .checking
    var denied: Bool { status == .denied || status == .unavailable }

    private static let prefix = "xecontrol.screen-invitation."
    private static let category = "xecontrol.screen-invitation"
    private static let acceptAction = "xecontrol.accept-invitation"
    private static let declineAction = "xecontrol.decline-invitation"
    private static let ignoreAction = "xecontrol.ignore-invitation"
    private var center: UNUserNotificationCenter?
    struct Prompt: Identifiable {
        let id: String
        let name: String
        let extending: Bool
        let requestToView: Bool

        init(id: String, name: String, extending: Bool = false, requestToView: Bool = false) {
            self.id = id
            self.name = name
            self.extending = extending
            self.requestToView = requestToView
        }

        func extensionDetail(_ lang: Lang) -> String {
            lang.t("接受后，本机将作为对方的扩展屏。只接收画面，不共享本机屏幕。",
                   "Use this Mac as their extended display? You’ll only receive video. Your screen won’t be shared.")
        }
    }
    @Published private(set) var prompt: Prompt?
    private struct Invitation {
        let id: String
        let expires: ContinuousClock.Instant
        let open, accept, decline: @MainActor () -> Void
        let ignore: (@MainActor () -> Void)?
    }
    private var invitation: Invitation?
    private var settingsRevision = 0
    private var authorization: Task<Void, Never>?

    func start() {
        #if !XE_TEST
        guard center == nil, Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        register(lang: .systemDefault)
        NotificationCenter.default.addObserver(self, selector: #selector(activated),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        activated()
        Task {
            let delivered = await center.deliveredNotifications()
            let stale = delivered.map { $0.request.identifier }.filter {
                $0.hasPrefix(Self.prefix) && $0 != invitation?.id
            }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
        #endif
    }

    private func register(lang: Lang, canIgnore: Bool = false) {
        let accept = UNNotificationAction(identifier: Self.acceptAction,
            title: lang.t("接受", "Accept"), options: [.foreground])
        let decline = UNNotificationAction(identifier: Self.declineAction,
            title: lang.t("仅拒绝这一次", "Decline once"), options: [.destructive])
        var actions = [accept, decline]
        if canIgnore {
            actions.append(UNNotificationAction(identifier: Self.ignoreAction,
                title: lang.t("忽略 15 分钟", "Ignore for 15 minutes"), options: []))
        }
        let category = UNNotificationCategory(identifier: Self.category, actions: actions,
            intentIdentifiers: [], options: [])
        center?.setNotificationCategories([category])
    }

    @objc private func activated() {
        Task { await checkAuthorization(prompt: false) }
    }

    func request() {
        start()
        Task { await checkAuthorization(prompt: true) }
    }

    @discardableResult
    private func checkAuthorization(prompt: Bool) async -> Bool {
        guard let center else {
            status = .unavailable
            return false
        }
        settingsRevision += 1
        let revision = settingsRevision
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined && prompt {
            status = .requesting
            if authorization == nil {
                authorization = Task {
                    defer { authorization = nil }
                    _ = try? await center.requestAuthorization(options: [.alert])
                }
            }
            await authorization?.value
            // Reactivation may have read the old status during the system sheet.
            // Fetch a fresh revision instead of leaving the UI at "requesting".
            return await checkAuthorization(prompt:false)
        }
        let result: Status
        if settings.authorizationStatus == .notDetermined {
            result = authorization != nil ? .requesting : .undetermined
        } else if settings.authorizationStatus == .denied || settings.alertSetting == .disabled || settings.alertStyle == .none {
            result = .denied
        } else if settings.alertSetting == .enabled && settings.alertStyle != .none {
            result = .enabled
        } else {
            result = .unavailable
        }
        if settingsRevision == revision { status = result }
        return result == .enabled
    }

    func openSettings() {
        guard center != nil, let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func present(name: String, lang: Lang, extending: Bool = false, requestToView: Bool = false,
                 expiresIn: TimeInterval = 45, open: @escaping @MainActor () -> Void,
                 accept: @escaping @MainActor () -> Void, decline: @escaping @MainActor () -> Void,
                 ignore: (@MainActor () -> Void)? = nil) {
        start()
        clear()
        guard expiresIn > 0, !(extending && requestToView) else { return }
        let id = Self.prefix + UUID().uuidString
        invitation = Invitation(id: id, expires: .now.advanced(by: .seconds(expiresIn)),
                                open: open, accept: accept, decline: decline, ignore: ignore)
        let offer = Prompt(id: id, name: name, extending: extending, requestToView: requestToView)
        prompt = offer
        #if XE_TEST
        return
        #else
        // Leave a quiet indication after a temporary banner disappears.
        // Never override an existing badge or take focus to get attention.
        if let dock = NSApp?.dockTile, (dock.badgeLabel ?? "").isEmpty {
            dock.badgeLabel = "1"
            hasDockBadge = true
        }
        guard let center else {
            status = .unavailable
            review(id)
            return
        }
        register(lang: lang, canIgnore: ignore != nil)
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = Self.category
        if requestToView {
            content.title = lang.t("主屏幕查看请求", "Request to view your main display")
            content.body = lang.t("「\(name)」请求查看你的整个主屏幕，包括通知。点按查看请求。",
                                  "\(name) wants to see your entire main display, including notifications. Click to review.")
        } else if extending {
            content.title = lang.t("扩展屏邀请 · 「\(name)」", "Extended display invitation from \(name)")
            content.body = offer.extensionDetail(lang)
        } else {
            content.title = lang.t("屏幕镜像邀请", "Screen mirroring invitation")
            content.body = lang.t("接收「\(name)」共享的画面？本机画面不会共享。","View the content shared by \(name)? Your screen stays private.")
        }
        Task {
            guard current(id) != nil else { return }
            // A nearby peer must never cause a system permission sheet.
            guard await checkAuthorization(prompt: false) else {
                review(id)
                return
            }
            guard current(id) != nil else { return }
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            } catch {
                if current(id) != nil {
                    status = .unavailable
                    review(id)
                }
            }
            if current(id) == nil { remove(id) }
        }
        #endif
    }

    private func current(_ id: String) -> Invitation? {
        guard let invitation, invitation.id == id, invitation.expires > .now else { return nil }
        return invitation
    }

    private var reviewedID: String?

    private func review(_ id: String) {
        guard reviewedID != id, let item = current(id) else { return }
        reviewedID = id
        NSApp?.activate()
        item.open()
    }

    func clear() {
        guard let id = invitation?.id else { return }
        invitation = nil
        prompt = nil
        if hasDockBadge, NSApp?.dockTile.badgeLabel == "1" { NSApp?.dockTile.badgeLabel = nil }
        hasDockBadge = false
        reviewedID = nil
        remove(id)
    }

    private func remove(_ id: String) {
        center?.removePendingNotificationRequests(withIdentifiers: [id])
        center?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        return await MainActor.run { current(id) != nil ? [.banner, .list] : [] }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        let action = response.actionIdentifier
        await handle(id: id, action: action)
    }

    #if XE_TEST
    var testInvitationID: String? { invitation?.id }
    func testRespond(to id: String, accept: Bool) {
        respond(to: id, accept: accept)
    }
    #endif

    func respond(to id: String, accept: Bool) {
        handle(id: id, action: accept ? Self.acceptAction : Self.declineAction)
    }

    func ignore(_ id: String) {
        handle(id: id, action: Self.ignoreAction)
    }

    private func handle(id: String, action: String) {
        guard let current = current(id) else { return }
        if action == Self.declineAction {
            clear()
            current.decline()
        } else if action == Self.ignoreAction, let ignore = current.ignore {
            clear()
            ignore()
        } else if action == Self.acceptAction {
            clear()
            current.accept()
        } else if action == UNNotificationDefaultActionIdentifier {
            NSApp?.activate()
            current.open()
        }
    }
}
