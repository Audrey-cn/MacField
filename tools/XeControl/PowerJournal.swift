import CryptoKit
import SwiftUI
import Darwin

// The journal is only for GUI changes to the paired Intel limits. It never
// authorizes a command. The caller still verifies the live pair and prompts.
struct PowerEntry: Codable, Equatable {
    enum Phase: String, Codable { case pending, active, expired, changed, restored, closed }
    let id: UUID
    let boot: Data
    let started: Date
    let original, before, target: Int
    var phase: Phase

    static func bootTag() -> Data? {
        let identifier = sys("kern.bootsessionuuid")
        guard UUID(uuidString: identifier) != nil else { return nil }
        return Data(SHA256.hash(data: Data(identifier.utf8)))
    }

    var valid: Bool {
        boot.count == 32 && started.timeIntervalSince1970.isFinite &&
        [original,before,target].allSatisfy { (25...253).contains($0) } &&
        before != target && (PowerProfile.exact(target) != nil || target == original) &&
        (phase != .active || target != original) && (phase != .restored || target == original)
    }
    var open: Bool { phase != .restored && phase != .closed }
    func isFresh(_ boot: Data?, _ now: Date) -> Bool {
        self.boot == boot && (0..<86_400).contains(now.timeIntervalSince(started))
    }
    func receipt(_ current: LimitPair?, _ boot: Data?, _ now: Date) -> PowerReceipt? {
        guard valid, phase == .active, isFresh(boot, now),
              let current, current.reversible, current.long == target else { return nil }
        return PowerReceipt(before: LimitPair(long: original, short: original, locked: false),
                            target: target, after: current)
    }
    func summary(_ language: Lang) -> String {
        let t = language.t
        let prefix = "\(original) W → \(target) W · "
        switch phase {
        case .active: return prefix + t("恢复前需重新核对当前值并授权。", "Verify the current limits and authorize before restoring.")
        case .pending:
            return "\(before) W → \(target) W · " + t("操作未确认。原始值为 \(original) W，请手动核对。", "Unconfirmed operation. Check the original \(original) W manually.")
        case .expired: return prefix + t("设备已重启或凭证已过期，请手动核对。", "Restarted or expired. Check manually.")
        case .changed: return prefix + t("读数已改变，暂停恢复。请手动核对。", "Limits changed. Review manually before continuing.")
        case .restored: return t("已授权恢复并读回 \(target) W。", "Authorized and verified restoration to \(target) W.")
        case .closed: return prefix + t("已关闭记录，未执行恢复。", "Record closed without restoring.")
        }
    }
}

// Keep an advisory lock across the authorization sheet. A second instance
// cannot replace a live operation. Compare the exact entry again on commit.
final class PowerJournal {
    enum Fault: Error { case busy, damaged, stale }
    static var directory: URL {
        #if XE_TEST
        return FileManager.default.temporaryDirectory.appending(path: "xe-power-test-" + String(getpid()))
        #else
        let name = Bundle.main.bundleIdentifier == "local.xecontrol.dashboard" ? "XeControl" : "XeControlDev"
        return URL.applicationSupportDirectory.appending(path: name + "/Power")
        #endif
    }
    private let lock: Int32
    private let file: URL
    init(_ root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var st = stat()
        guard lstat(root.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { throw Fault.damaged }
        file = root.appending(path:"limits-v1")
        let fd = open(root.appending(path:"write.lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            if errno == EWOULDBLOCK { throw Fault.busy }
            throw Fault.damaged
        }
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_nlink == 1 else { close(fd); throw Fault.damaged }
        lock = fd
    }
    deinit { close(lock) }

    func read() throws -> PowerEntry? {
        let fd = open(file.path,O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Fault.damaged }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_nlink == 1, st.st_mode & 0o077 == 0, (33...4096).contains(st.st_size) else { throw Fault.damaged }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let sealed = try handle.read(upToCount:4097), sealed.count == st.st_size,
              Data(SHA256.hash(data: sealed.dropFirst(32))) == sealed.prefix(32),
              let entry = try? JSONDecoder().decode(PowerEntry.self, from: sealed.dropFirst(32)),
              entry.valid else { throw Fault.damaged }
        return entry
    }

    func replace(_ expected: PowerEntry?, with next: PowerEntry?) throws {
        guard try read() == expected else { throw Fault.stale }
        guard let next else {
            if expected != nil { try FileManager.default.removeItem(at:file) }
            return
        }
        guard next.valid else { throw Fault.damaged }
        let data = try JSONEncoder().encode(next)
        let bytes = Data(SHA256.hash(data:data)) + data
        let tmp = file.deletingLastPathComponent().appending(path: UUID().uuidString)
        let fd = open(tmp.path, O_WRONLY | O_EXCL | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Fault.damaged }
        defer { close(fd); unlink(tmp.path) }
        try FileHandle(fileDescriptor:fd, closeOnDealloc:false).write(contentsOf:bytes)
        guard fsync(fd) == 0, rename(tmp.path,file.path) == 0, try read() == next else { throw Fault.damaged }
    }
}

@MainActor final class PowerSession: ObservableObject {
    @Published private(set) var entry: PowerEntry?
    @Published private(set) var receipt: PowerReceipt?
    @Published private(set) var fault: PowerJournal.Fault?
    @Published var busy = false
    private let root: URL
    private let boot: Data?
    private let clock: () -> Date
    private var operation: (PowerJournal, PowerEntry?, PowerEntry)?
    init(root: URL = PowerJournal.directory, boot: Data? = PowerEntry.bootTag(), clock: @escaping () -> Date = Date.init) {
        self.root = root
        self.boot = boot
        self.clock = clock
        if FileManager.default.fileExists(atPath:root.path) { reconcile(nil) }
    }

    func reconcile(_ actual: LimitPair?) {
        guard operation == nil else { return }
        if actual == nil && entry == nil && !FileManager.default.fileExists(atPath:root.path) { return }
        do {
            let file = try PowerJournal(root)
            var stored = try file.read()
            // Another GUI may have completed a new write between hardware
            // sampling and this lock. Never invalidate its newer receipt
            // using a reading obtained before that transaction.
            if actual != nil && entry != stored {
                entry = stored
                receipt = nil
                fault = nil
                return
            }
            if var active = stored, active.phase == .active {
                if boot != nil && !active.isFresh(boot, clock()) { active.phase = .expired }
                else if let actual, !actual.reversible || actual.long != active.target { active.phase = .changed }
                if active != stored { try file.replace(stored, with:active); stored = active }
            }
            entry = stored
            receipt = stored?.receipt(actual, boot, clock())
            fault = nil
        } catch { failed(error) }
    }
    private func failed(_ error: Error) {
        fault = error as? PowerJournal.Fault ?? .damaged
        receipt = nil
    }
    var bootKnown: Bool { boot != nil }
    var ready: Bool { boot != nil && fault == nil && (entry?.open != true || receipt != nil) }
    func prepare(_ before: LimitPair?, target: Int, restoring: PowerReceipt?) -> Bool {
        guard let boot, let before, before.reversible, operation == nil, ready else { return false }
        let now = clock()
        let prior = entry?.receipt(before, boot, now)
        guard entry?.open != true || prior != nil else { reconcile(before); return false }
        if let restoring {
            guard prior == restoring, restoring.original.long == target else { return false }
        } else if PowerProfile.exact(target) == nil { return false }
        let pending = PowerEntry(id:UUID(),boot:boot,started:prior == nil ? now : entry!.started,
                                 original:prior?.original.long ?? before.long,before:before.long,target:target,phase:.pending)
        do {
            let file = try PowerJournal(root)
            try file.replace(entry,with:pending)
            operation = (file,entry,pending)
            receipt = nil
            entry = pending
            return true
        } catch { failed(error); return false }
    }
    func finish(_ result: PowerOutcome, actual: LimitPair?) {
        guard let (file, prior, pending) = operation else { return }
        defer { operation = nil }
        do {
            var value = pending
            var next: PowerEntry?
            if result == .verified, let actual, actual.reversible, actual.long == pending.target {
                value.phase = value.original == value.target ? .restored : .active
                next = value
            } else if result == .notStarted || result == .stale {
                // The privileged command was never started. Retain the old
                // receipt, but invalidate it if a new external value is known.
                next = prior
                if let actual, next?.phase == .active, !actual.reversible || actual.long != pending.before {
                    next?.phase = .changed
                }
            } else if let actual, actual.long == value.before && actual.reversible && result == .failed {
                next = prior
            } else {
                // Interrupted or mismatch. The user can review the original
                // value but the app must never promote this to a receipt.
                next = pending
            }
            try file.replace(pending,with:next)
            entry = next
            receipt = next?.receipt(actual, boot, clock())
            fault = nil
        } catch { failed(error) }
    }

    func closeNote(_ expected: PowerEntry) {
        guard operation == nil, entry == expected, expected.open else { return }
        do {
            var closed = expected
            closed.phase = .closed
            try PowerJournal(root).replace(expected,with:closed)
            entry = closed
            receipt = nil
            fault = nil
        } catch { failed(error) }
    }
}
