#if XE_GUI
import AppKit
import Combine
import Network

// One monitor per main wire. Older peers without ping support use TCP keepalive.
@MainActor final class LanLinkHealth {
    enum Event { case waiting, restored, expired, denied }

    private weak var connection: NWConnection?
    private var report: ((Event) -> Void)?
    private var deadline: Task<Void, Never>?
    private var idleCheck: Task<Void, Never>?
    private var lastRead = ContinuousClock.now
    private enum Transport { case connecting, waiting, ready }
    private var transport = Transport.connecting
    private var generation: UInt64 = 0
    private var viable = true
    private var pathAvailable = true
    private var last: Event?
    private let grace: Duration

    init(grace: Duration = .seconds(8)) { self.grace = grace }

    func watch(_ connection: NWConnection, report: @escaping (Event) -> Void) {
        stop()
        let session = generation
        self.connection = connection
        self.report = report
        // Wire starts every NWConnection on the main queue.
        connection.viabilityUpdateHandler = { [weak self] value in
            MainActor.assumeIsolated {
                guard let self, self.generation == session else { return }
                self.viability(value)
            }
        }
        connection.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                guard let self, self.generation == session else { return }
                self.pathChanged(path)
            }
        }
        // An accepted invitation has already reached ready before attach.
        switch connection.state {
        case .ready: ready()
        case .waiting: waiting()
        default: break
        }
    }

    func stop() {
        // Removing the handlers cannot retract work already queued on .main.
        generation &+= 1
        transport = .connecting
        viable = true
        pathAvailable = true
        last = nil
        deadline?.cancel()
        deadline = nil
        idleCheck?.cancel()
        idleCheck = nil
        report = nil
        connection?.viabilityUpdateHandler = nil
        connection?.pathUpdateHandler = nil
        connection = nil
    }

    // A remote radio can disappear while the local path stays satisfied.
    // Count progress on large partial pictures too. Never infer a disconnect
    // from a static desktop, or from one late wake-up of the main actor.
    func receivedBytes() {
        if idleCheck != nil { lastRead = .now }
    }

    func monitorPeer(probe: @escaping @MainActor () -> Void) {
        guard report != nil, idleCheck == nil else { return }
        lastRead = .now
        idleCheck = Task { [weak self, interval = grace / 4] in
            var unanswered = 0
            var sent: ContinuousClock.Instant?
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                if let sent, lastRead >= sent { unanswered = 0 }
                let now = ContinuousClock.now
                guard now - lastRead >= interval else { continue }
                if unanswered >= 3 {
                    finish(.expired)
                    return
                }
                sent = now
                unanswered += 1
                probe()
            }
        }
    }

    func waiting() {
        transport = .waiting
        pathChanged(connection?.currentPath)
    }

    func ready() {
        transport = .ready
        pathChanged(connection?.currentPath)
    }

    func viability(_ value: Bool) {
        viable = value
        update()
    }

    private func pathChanged(_ path: NWPath?) {
        if path?.unsatisfiedReason == .localNetworkDenied {
            finish(.denied)
            return
        }
        pathAvailable = path == nil || path?.status == .satisfied
        update()
    }

    private func update() {
        guard let report else { return }
        // Initial path updates precede .ready. Wire owns the handshake timeout.
        guard transport != .connecting else { return }
        if transport == .ready && viable && pathAvailable {
            deadline?.cancel()
            deadline = nil
            guard last != .restored else { return }
            last = .restored
            report(.restored)
        } else if deadline == nil {
            deadline = Task { [weak self, grace] in
                do { try await Task.sleep(for: grace) } catch { return }
                // Recovery may cancel us after sleep returns but before we resume.
                guard !Task.isCancelled else { return }
                self?.finish(.expired)
            }
            last = .waiting
            report(.waiting)
        }
    }

    private func finish(_ event: Event) {
        let callback = report
        stop()
        callback?(event)
    }
}

// Screen lock and fast user switching can overlap. Re-enabling invitations
// requires both to clear, and never restores the previous session.
@MainActor final class LanSessionGuard {
    private var locked: Bool
    private var onConsole: Bool
    private var subscriptions = Set<AnyCancellable>()
    var active: Bool { onConsole && !locked }

    init(session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) {
        locked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        onConsole = session?[kCGSessionOnConsoleKey] as? Bool ?? false
    }

    func observe(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
                 distributed: NotificationCenter = DistributedNotificationCenter.default(),
                 changed: @escaping (Bool) -> Void) {
        subscriptions.removeAll()
        let lock = Notification.Name("com.apple.screenIsLocked")
        let unlock = Notification.Name("com.apple.screenIsUnlocked")
        for (center, name) in [(workspace, NSWorkspace.sessionDidResignActiveNotification),
                               (workspace, NSWorkspace.sessionDidBecomeActiveNotification),
                               (distributed, lock), (distributed, unlock)] {
            center.publisher(for: name).sink { [weak self] _ in
                // Preserve lock/unlock order even when both arrive in one run-loop turn.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let previous = self.active
                    if name == lock || name == unlock { self.locked = name == lock }
                    else { self.onConsole = name == NSWorkspace.sessionDidBecomeActiveNotification }
                    if previous != self.active { changed(self.active) }
                }
            }.store(in: &subscriptions)
        }
    }
}
#endif
