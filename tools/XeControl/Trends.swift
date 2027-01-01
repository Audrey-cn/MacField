import SwiftUI
import Darwin
import Metal
import SystemConfiguration
import os

struct Counters: Sendable {
    let time: Date
    let uptime: Double
    let busy, idle, energy: UInt64?
    let temperature: Double?
    var graphics: GraphicsMemory? = nil
    var gpuCounter: GPUPoint? = nil
    var thermalAlert: Bool? = nil
    var powerPolicy: RecordedPowerPolicy? = nil
    var ramUsedGiB: Double? = nil
    var ramTotalGiB: Double? = nil
    var gpuAllocMiB: Double? = nil
    struct Link: Hashable, Sendable {
        let name: String
        let index: UInt16
        let bits: Int
    }

    struct Bytes: Sendable {
        let rx, tx: UInt64
    }

    typealias Network = [Link: Bytes]
    var network: Network? = nil

    static func memoryUsageGiB() -> (used: Double, total: Double)? {
        var vm = vm_statistics64()
        // Use the rev1 prefix through the last compressor field. Newer SDKs
        // include tag storage and prefetch counters unknown to Tahoe kernels.
        guard let offset=MemoryLayout<vm_statistics64>.offset(of:\.total_uncompressed_pages_in_compressor) else { return nil }
        let requested=mach_msg_type_number_t((offset+MemoryLayout<UInt64>.size)/MemoryLayout<integer_t>.size)
        var count=requested
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let rc = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(port, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard rc == KERN_SUCCESS, count >= requested, host_page_size(port, &pageSize) == KERN_SUCCESS else { return nil }
        let pages = UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
        let used = Double(pages) * Double(pageSize) / 1_073_741_824.0
        let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        return (used, total)
    }

    static func cpuTicks() -> (busy:UInt64,idle:UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(port, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        let (user, system, idle, nice) = info.cpu_ticks
        guard result == KERN_SUCCESS else { return nil }
        return (UInt64(user) + UInt64(system) + UInt64(nice),UInt64(idle))
    }

    private final class LinkTypes: @unchecked Sendable {
        private let lock = NSLock()
        private var topology: [UInt16: String] = [:]
        private var physical: [UInt16: String] = [:]
        private var retryAfter: TimeInterval = 0
        private var retryDelay: TimeInterval = 2

        func select(_ links: [UInt16: String]) -> [UInt16: String] {
            lock.lock()
            defer { lock.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            if topology == links {
                if now < retryAfter { return physical }
            } else {
                topology = links
                physical = [:]
                retryDelay = 2
            }
            guard !links.isEmpty else { return [:] }
            // Wi-Fi Direct and VM bridges can remain absent from SystemConfiguration
            // forever. Retry a late USB registration promptly, then back off.
            retryAfter = now + retryDelay
            retryDelay = min(60, retryDelay * 2)
            guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return physical }
            var names = Set<String>()
            var classified = Set<String>()
            for interface in interfaces {
                guard let type = SCNetworkInterfaceGetInterfaceType(interface),
                      let name = SCNetworkInterfaceGetBSDName(interface) else { continue }
                classified.insert(name as String)
                if type == kSCNetworkInterfaceTypeEthernet || type == kSCNetworkInterfaceTypeIEEE80211 {
                    names.insert(name as String)
                }
            }
            physical = links.filter { names.contains($0.value) }
            if links.values.allSatisfy(classified.contains) { retryAfter = .infinity }
            return physical
        }
    }

    private static let linkTypes = LinkTypes()

    // Count IP-capable Ethernet and Wi-Fi links, including USB adapters.
    // A VPN or bridge can carry the same packets as its underlying link.
    static func networkBytes() -> Network? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var addressed = Set<String>()
        var links: [UInt16: String] = [:]
        var fallback: Network = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let item = cursor {
            let entry = item.pointee
            cursor = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            guard let address = entry.ifa_addr,
                  active(entry.ifa_flags) else { continue }
            let family = Int32(address.pointee.sa_family)
            if family == AF_INET || family == AF_INET6 {
                addressed.insert(name)
            } else if family == AF_LINK,
                      let typeOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_type),
                      let indexOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_index),
                      Int(address.pointee.sa_len) > typeOffset,
                      UnsafeRawPointer(address).load(fromByteOffset: typeOffset, as: UInt8.self) == UInt8(IFT_ETHER) {
                let index = UnsafeRawPointer(address).loadUnaligned(fromByteOffset: indexOffset, as: UInt16.self)
                links[index] = name
                if let data = entry.ifa_data {
                    let info = data.assumingMemoryBound(to: if_data.self).pointee
                    fallback[Link(name: name, index: index, bits: 32)] =
                        Bytes(rx: UInt64(info.ifi_ibytes), tx: UInt64(info.ifi_obytes))
                }
            }
        }
        links = linkTypes.select(links.filter { addressed.contains($0.value) })
        guard !links.isEmpty else { return nil }
        if let snapshot = network64(links) { return snapshot }
        let available = fallback.filter { links[$0.key.index] == $0.key.name }
        return available.isEmpty ? nil : available
    }

    private static func active(_ flags: UInt32) -> Bool {
        let required = UInt32(IFF_UP | IFF_RUNNING)
        return flags & required == required && flags & UInt32(IFF_LOOPBACK) == 0
    }

    static func network64(_ links: [UInt16: String]) -> Network? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0, size <= buffer.count else { return nil }
        return buffer.withUnsafeBytes { parseLinks(UnsafeRawBufferPointer(rebasing: $0.prefix(size)), links) }
    }

    static func parseLinks(_ buffer: UnsafeRawBufferPointer, _ links: [UInt16: String]) -> Network? {
        var result: Network = [:]
        var offset = 0
        while offset < buffer.count {
            guard buffer.count - offset >= 4 else { return nil }
            let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            guard length >= 4, length <= buffer.count - offset,
                  buffer[offset + 2] == UInt8(RTM_VERSION) else { return nil }
            if buffer[offset + 3] == UInt8(RTM_IFINFO2) {
                guard length >= MemoryLayout<if_msghdr2>.size else { return nil }
                let header = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                if let name = links[header.ifm_index], active(UInt32(bitPattern: header.ifm_flags)) {
                    let key = Link(name: name, index: header.ifm_index, bits: 64)
                    result[key] = Bytes(rx: header.ifm_data.ifi_ibytes, tx: header.ifm_data.ifi_obytes)
                }
            }
            offset += length
        }
        return result.count == links.count ? result : nil
    }

    func rate(after old: Counters, direction: KeyPath<Bytes, UInt64>) -> Double? {
        guard let network, let previous = old.network else { return nil }
        var delta: Double?
        for (link, bytes) in network {
            guard let before = previous[link] else { continue }
            let start = before[keyPath: direction], end = bytes[keyPath: direction]
            let change: UInt64
            if end >= start {
                change = end - start
            } else {
                // Only accept a small crossing of the 32-bit boundary over one tick.
                let limit = UInt64(UInt32.max) + 1
                guard link.bits == 32, start < limit, uptime - old.uptime <= 1.25,
                      limit - start + end <= 64 * 1024 * 1024 else { continue }
                change = limit - start + end
            }
            delta = (delta ?? 0) + Double(change)
        }
        return delta.map { $0 / 1e6 / (uptime - old.uptime) }
    }

    static func read() -> Self { read(fields: nil) }

    // nil requests the full recording, including fields with no menu item.
    static func read(fields: Set<String>?) -> Self {
        let full = fields == nil
        let ticks = full || fields?.contains("cpu") == true ? cpuTicks() : nil
        let intel = XeHost.current.isIntel
        let temp = intel && (full || fields?.contains("temp") == true) ? xeCPUTemperature() : 0
        let mem = full || fields?.contains("memory") == true ? memoryUsageGiB() : nil
        let gpu = full || fields?.contains("gpu") == true
        let gpuAlloc = full ? MTLCreateSystemDefaultDevice().map { Double($0.currentAllocatedSize) / 1_048_576.0 } : nil
        let network = full || fields?.contains("net") == true ? networkBytes() : nil
        return Self(time: Date(), uptime: ProcessInfo.processInfo.systemUptime,
                    busy:ticks?.busy, idle:ticks?.idle,
                    energy: intel && (full || fields?.contains("watts") == true) ? UInt64(sys("debug.xe_pkg_energy_uj")) : nil,
                    temperature: temp > 0 ? temp : nil,
                    graphics: gpu ? .read() : nil, gpuCounter: gpu ? GPUActivity.sample() : nil,
                    thermalAlert: full ? [.serious,.critical].contains(ProcessInfo.processInfo.thermalState) : nil,
                    powerPolicy: full ? RecordedPowerPolicy(limitW:intel ? kernelPowerLimitW() : nil,
                                                           lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled) : nil,
                    ramUsedGiB: mem?.used, ramTotalGiB: mem?.total, gpuAllocMiB: gpuAlloc,
                    network: network)
    }
}

struct Reading: Sendable {
    let time: Date
    let cpu, watts, temperature: Double?
    let ramUsedGiB, ramTotalGiB, gpuAllocMiB: Double?
    let downMBps, upMBps: Double?
    let uptime: TimeInterval
    private(set) var interval: Double?
    private(set) var predecessor: Date?

    let thermalAlert: Bool?
    let powerPolicy:RecordedPowerPolicy?
    let graphics: GraphicsMemory?
    let gpuUsage, gpuWatts: Double?
    var sharedMiB: Double? { graphics?.sharedBytes.map { Double($0) / 1048576 } }

    func current(at now:Date) -> Bool { (0..<3).contains(now.timeIntervalSince(time)) }

    init(_ now: Counters, after old: Counters?) {
        time = now.time
        uptime = now.uptime
        graphics = now.graphics
        let delta = old.flatMap { prev -> Double? in
            guard now.time > prev.time, now.time.timeIntervalSince(prev.time) < 2.5 else { return nil }
            return now.gpuCounter?.reading(after:prev.gpuCounter,seconds:now.uptime-prev.uptime)
        }
        switch now.gpuCounter {
        case .residency, .missingResidency:
            gpuUsage = delta
            gpuWatts = nil
        default:
            // Double.init alone selects init(bitPattern:) for UInt64 on Swift 6.
            gpuUsage = now.graphics?.gpuPercent.map { Double($0) }
            gpuWatts = delta
        }
        thermalAlert = now.thermalAlert
        powerPolicy = now.powerPolicy
        temperature = now.temperature
        ramUsedGiB = now.ramUsedGiB
        ramTotalGiB = now.ramTotalGiB
        gpuAllocMiB = now.gpuAllocMiB
        guard let old, now.uptime > old.uptime, now.uptime - old.uptime < 2.5,
              time > old.time, time.timeIntervalSince(old.time) < 2.5 else {
            cpu = nil
            watts = nil
            downMBps = nil
            upMBps = nil
            return
        }
        interval = now.uptime - old.uptime
        predecessor = old.time
        if let b = now.busy, let i = now.idle, let b0 = old.busy, let i0 = old.idle, b >= b0, i >= i0 {
            let ticks = Double(b - b0) + Double(i - i0)
            cpu = ticks > 0 ? Double(b - b0) / ticks * 100 : nil
        } else { cpu = nil }
        if let e = now.energy, let e0 = old.energy, e >= e0 {
            watts = Double(e - e0) / 1e6 / (now.uptime - old.uptime)
        } else { watts = nil }
        downMBps = now.rate(after: old, direction: \.rx)
        upMBps = now.rate(after: old, direction: \.tx)
    }
}

// One writer across cooperating XeControl processes. No polling or waiting
// on another window. A process exit releases the descriptor automatically.
private final class HistoryLease {
    private let fd: Int32
    init?() {
        #if XE_TEST
        let ns = Int(ProcessInfo.processInfo.environment["XE_LOCK_PARENT"] ?? "") ?? Int(getpid())
        let root = FileManager.default.temporaryDirectory.appending(path:"xe-history-test-\(ns)")
        #else
        let root = URL.applicationSupportDirectory.appending(path:"XeControl/History")
        #endif
        do {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        } catch { return nil }
        var info = stat()
        guard lstat(root.path,&info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return nil }
        let handle = open(root.appending(path:"change.lock").path,
                          O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { return nil }
        guard fstat(handle,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            close(handle)
            return nil
        }
        fd = handle
    }
    deinit { close(fd) }
}

@MainActor final class TrendHistory: ObservableObject {
    let focus = AppFocus()
    private let store: UserDefaults
    // New workload types cannot be decoded by 2.11. Leave its archive intact
    // on upgrade and write v3 only on the first successful save or annotation.
    private static let key = "savedSessions3"
    private static let legacy = "savedSessions2"
    private static let decisionKey = "xe.manualDecision1"
    private var sourceKey = "savedSessions3"
    private var source: Data?
    @Published private(set) var decision: ManualDecision?

    @Published private(set) var records = [SessionSummary]()
    @Published private(set) var savedAt: Date?
    @Published var saveError = false
    private static let trialKey = "xe.pendingTrial1"
    private var targets = [Date:AppFocus.Target]()
    @Published private(set) var pendingRestore:Trial?
    @Published private(set) var restoreError = false
    private var damagedNote: NSObject?
    private var observedLegacy: NSObject?
    private var observedCurrent: NSObject?
    // UserDefaults may be shared by independently launched copies. Synchronize
    // at both ends of the short critical section, never while sampling.
    private func writer() -> HistoryLease? {
        guard let lease = HistoryLease(), store.synchronize() else { saveError = true; return nil }
        return lease
    }
    private func finish(_ lease:HistoryLease) {
        if !store.synchronize() { saveError = true }
        withExtendedLifetime(lease) {}
    }
    var canArchiveNote: Bool { damagedNote != nil && start == nil }
    func reloadNote() {
        guard start == nil else { return }
        pendingRestore = nil
        damagedNote = nil
        restoreError = false
        guard let stored = store.object(forKey:Self.trialKey) as? NSObject else { return }
        if let data = stored as? Data, let record = try? JSONDecoder().decode(Trial.self,from:data), record.valid {
            pendingRestore = record
        } else {
            damagedNote = stored
            restoreError = true
        }
    }
    // Only move the exact unreadable value the user reviewed. Preserve it
    // separately and recheck the live note before removing the obsolete key.
    @discardableResult func archiveUnreadableNote() -> Bool {
        guard let lease = writer() else { return false }
        defer { finish(lease) }
        guard canArchiveNote, let damagedNote,
              damagedNote.isEqual(store.object(forKey:Self.trialKey)) else { reloadNote(); return false }
        let key = "xe.archivedTrial." + UUID().uuidString
        store.set(damagedNote,forKey:key)
        guard damagedNote.isEqual(store.object(forKey:key)),
              damagedNote.isEqual(store.object(forKey:Self.trialKey)) else { reloadNote(); return false }
        store.removeObject(forKey:Self.trialKey)
        reloadNote()
        return !restoreError && pendingRestore == nil
    }
    private func rememberSources() {
        observedLegacy = store.object(forKey:Self.legacy) as? NSObject
        observedCurrent = store.object(forKey:Self.key) as? NSObject
    }
    private var unchanged: Bool {
        observedLegacy == store.object(forKey:Self.legacy) as? NSObject &&
        observedCurrent == store.object(forKey:Self.key) as? NSObject
    }
    func reloadSaved() {
        guard let lease = writer() else { return }
        defer { finish(lease) }
        let current = TrendHistory(store:store)
        guard current.unchanged else { saveError = true; return }
        if start != nil {
            // Keep the live counters. A retest may resume only against the
            // exact reference and recovery plan it started with.
            guard !current.saveError else { saveError = true; return }
            if let id = retest?.baseline {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                guard let old = records.first(where:{ $0.id == id }),
                      let latest = current.records.first(where:{ $0.id == id }),
                      let bytes = try? encoder.encode(old), bytes == (try? encoder.encode(latest)),
                      current.pendingRestore == retest?.plan, !current.restoreError,
                      retest?.recovery == nil || current.decision == decision else { saveError = true; return }
            }
        }
        records = current.records
        sourceKey = current.sourceKey
        source = current.source
        observedLegacy = current.observedLegacy
        observedCurrent = current.observedCurrent
        targets.removeAll()
        decision = current.decision
        savedAt = nil
        saveError = current.saveError
        pendingRestore = current.pendingRestore
        damagedNote = current.damagedNote
        restoreError = current.restoreError
    }
    func prepare(_ trial:Trial) -> Bool {
        guard start == nil, !paused, !saveError, let lease = writer() else { return false }
        defer { finish(lease) }
        guard source == store.data(forKey:sourceKey),
              sourceKey == Self.key || store.object(forKey:Self.key) == nil else { saveError = true; return false }
        reloadNote()
        guard pendingRestore == nil, !restoreError, store.object(forKey:Self.trialKey) == nil,
              records.contains(where:{ $0.id == trial.baseline && $0.context?.units != nil }),
              trial.valid, let data = try? JSONEncoder().encode(trial) else { return false }
        store.set(data,forKey:Self.trialKey)
        guard store.data(forKey:Self.trialKey) == data else { restoreError = true; return false }
        pendingRestore = trial
        return true
    }
    func finishTrial(_ trial:Trial,reported:ManualDecision.Outcome) {
        guard start == nil, pendingRestore == trial, let lease = writer() else { return }
        defer { finish(lease) }
        guard let data = store.data(forKey:Self.trialKey),
              (try? JSONDecoder().decode(Trial.self,from:data)) == trial else { reloadNote(); return }
        let choice = ManualDecision(change:trial.change,reported:reported,date:Date(),trial:trial)
        guard let bytes = try? JSONEncoder().encode(choice) else { return }
        store.set(bytes,forKey:Self.decisionKey)
        guard store.data(forKey:Self.decisionKey) == bytes, store.data(forKey:Self.trialKey) == data else { return }
        store.removeObject(forKey:Self.trialKey)
        guard store.object(forKey:Self.trialKey) == nil else { return }
        decision = choice
        pendingRestore = nil
    }
    private var recordingStamp:SeriesStamp?
    private var browserStart:ContinuousClock.Instant?
    enum BindingState { case ready, select, different, confirm, scope, identity }
    func binding(_ run:SessionSummary) -> BindingState {
        guard run.observesApp else { return focus.target == nil && !focus.unavailable ? .ready : .different }
        guard let target = focus.target, !focus.ended, AppFocus.read(target.id)?.birth == target.birth else { return .select }
        guard (run.appUsage?.scope ?? .mainOnly) == focus.scope else { return .scope }
        guard run.context?.stampLost != true,
              (run.appUsage?.pair != nil) == (focus.peer != nil) else { return .identity }
        if let seal=run.context?.stamp {
            guard seal.valid,seal==SeriesStamp(focus,series:seal.series) else { return .identity }
        }
        guard let prior = targets[run.id] else { return .confirm }
        if prior.id == target.id && prior.birth == target.birth { return .ready }
        // A relaunch needs explicit user confirmation. Never silently accept a
        // different still-running process, even when the display names match.
        return AppFocus.read(prior.id)?.birth == prior.birth ? .different : .confirm
    }
    init(store:UserDefaults = .standard) {
        self.store = store
        rememberSources()
        reloadNote()
        if let bytes = store.data(forKey:Self.decisionKey) {
            decision = try? JSONDecoder().decode(ManualDecision.self,from:bytes)
        }
        if store.object(forKey:Self.key) == nil { sourceKey = Self.legacy }
        if store.object(forKey:sourceKey) != nil {
            source = store.data(forKey:sourceKey)
            if let source, let previous = try? JSONDecoder().decode([SessionSummary].self,from:source) {
                records = Array(previous.prefix(20))
            } else { saveError = true }
        }
    }

    private var trialMatchesRecording: Bool {
        if let recovery = retest?.recovery {
            guard let decision, decision.trial?.id == recovery, decision.reported == .restored,
                  let raw = store.data(forKey:Self.decisionKey),
                  (try? JSONDecoder().decode(ManualDecision.self,from:raw)) == decision else { return false }
        }
        guard let retest else {
            if let damagedNote { return damagedNote.isEqual(store.object(forKey:Self.trialKey)) }
            guard let pendingRestore else { return store.object(forKey:Self.trialKey) == nil }
            guard let bytes = store.data(forKey:Self.trialKey) else { return false }
            return (try? JSONDecoder().decode(Trial.self,from:bytes)) == pendingRestore
        }
        guard let plan = retest.plan else { return store.object(forKey:Self.trialKey) == nil }
        guard let data = store.data(forKey:Self.trialKey) else { return false }
        return (try? JSONDecoder().decode(Trial.self,from:data)) == plan
    }
    private func persist(_ updated:[SessionSummary]) -> Bool {
        guard let lease = writer() else { return false }
        defer { finish(lease) }
        guard let bytes = try? JSONEncoder().encode(updated), trialMatchesRecording,
              store.data(forKey:sourceKey) == source,
              (store.object(forKey:sourceKey) == nil) == (source == nil),
              sourceKey == Self.key || store.object(forKey:Self.key) == nil else { saveError = true; return false }
        store.set(bytes,forKey:Self.key)
        guard store.data(forKey:Self.key) == bytes else { saveError = true; return false }
        observedCurrent = bytes as NSData
        source = bytes
        sourceKey = Self.key
        records = updated
        return true
    }
    // Start a new series only after rechecking the restored run and its
    // live binding. Never reuse its stamp, adjustment or completed amount.
    func restartBaseline(_ selected:SessionSummary,confirmed:Bool)->Bool {
        guard confirmed,start==nil,!paused,!saveError,store.synchronize(),
              source==store.data(forKey:sourceKey),
              sourceKey==Self.key || store.object(forKey:Self.key)==nil,
              let run=records.first(where:{$0.id==selected.id}),run.workload==selected.workload,
              run.context?.recovery==selected.context?.recovery,
              RetestDrift.current(run,in:records,decision:decision) != nil else {return false}
        reloadNote()
        guard pendingRestore==nil,!restoreError,focus.buildIsCurrent,
              run.context?.stamp==nil || focus.checkSeries else {return false}
        if run.context?.stamp==nil {
            guard let data=store.data(forKey:Self.decisionKey),
                  (try? JSONDecoder().decode(ManualDecision.self,from:data))==decision else {return false}
        }
        let state=binding(run)
        guard state == .ready || state == .confirm else {return false}
        begin(run.workload)
        if run.context?.stamp != nil && recordingStamp == nil {start=nil;return false}
        return start != nil
    }
    @Published private(set) var retest: WorkContext?
    func begin(_ kind:Workload, repeating baseline: SessionSummary? = nil, change: WorkChange? = nil, plan:Trial? = nil, confirmed:Bool = false, recovery:UUID? = nil) {
        guard start == nil, !paused else { return }
        if let selected = baseline {
            guard !saveError, let change, let baseline = records.first(where:{ $0.id == selected.id }),
                  baseline.workload == kind, let units = baseline.context?.units,
                  units == selected.context?.units, WorkContext.valid(units) else { return }
            guard source == store.data(forKey:sourceKey),
                  sourceKey == Self.key || store.object(forKey:Self.key) == nil else { saveError = true; return }
            reloadNote()
            guard !restoreError, (change == .repeatOnly ? pendingRestore == nil && plan == nil : plan != nil) else { return }
            let state = binding(baseline)
            guard state == .ready || (state == .confirm && confirmed),
                  !baseline.observesApp || baseline.coveredApp else { return }
            if let plan {
                guard plan.baseline == baseline.id, plan.change == change, plan == pendingRestore,
                      let data = store.data(forKey:Self.trialKey),
                      (try? JSONDecoder().decode(Trial.self,from:data)) == plan else { return }
            }
            if let recovery {
                guard change == .repeatOnly, let review = RestorationReview(decision,records),
                      review.trial.id == recovery, review.baseline.id == baseline.id,
                      let data = store.data(forKey:Self.decisionKey),
                      (try? JSONDecoder().decode(ManualDecision.self,from:data)) == decision else {
                    saveError = true
                    return
                }
            }
            retest = WorkContext(units:nil,baseline:baseline.id,change:change,matched:false,plan:plan,recovery:recovery)
        } else { guard recovery == nil else { return }; retest = nil }
        recordingStamp=nil
        if let reference=baseline {
            recordingStamp=records.first(where:{$0.id==reference.id})?.context?.stamp
        } else if focus.checkSeries {
            recordingStamp=SeriesStamp(focus)
        }
        savedAt = nil
        workload = kind
        // Follow a legacy reference on its original clock for the entire chain.
        let reference = records.first { $0.id == retest?.baseline }
        start = Date()
        if kind == .browser && (retest == nil || reference?.context?.recordedSeconds != nil) {
            browserStart = .now
        }
    }
    @discardableResult func save() -> Bool {
        let elapsed = browserStart.map { $0.duration(to: .now).components }
        guard var summary, !saveError, !records.contains(where:{ $0.id == summary.id }) else { return false }
        summary.context = retest
        if let elapsed {
            var context = summary.context ?? WorkContext()
            context.recordedSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            summary.context = context
        }
        if recordingStamp != nil || (retest==nil && focus.checkSeries) {
            var context=summary.context ?? WorkContext()
            if let stamp=recordingStamp,SeriesStamp(focus,series:stamp.series)==stamp {
                context.stamp=stamp
            } else {
                context.stampLost=true
                context.failedSeries=recordingStamp?.series
            }
            summary.context=context
        }
        summary.cpuThreads = ProcessInfo.processInfo.activeProcessorCount
        summary.appUsage = focus.summary
        summary.appRequested = focus.target != nil || focus.unavailable
        var updated = [summary] + records
        if updated.count > 20 {
            // Once the reminder has been resolved, the earliest reference can
            // still be the next record evicted, even while saving its follow-up.
            var reserved = Set([retest?.baseline,pendingRestore?.baseline].compactMap { $0 })
            if let follow = RestorationReview(decision,updated) {
                reserved.insert(follow.baseline.id)
                // Retain the preceding linked trial while its recovery is
                // the next baseline, including before run five is annotated.
                if let token=follow.baseline.context?.recovery,
                   let prior=updated.first(where:{ $0.context?.plan?.id==token }),
                   let original=follow.baseline.context?.baseline,prior.context?.baseline==original {
                    reserved.insert(original)
                    reserved.insert(prior.id)
                }
                if let adjustment = follow.adjustment { reserved.insert(adjustment.id) }
                if let restored = follow.restored { reserved.insert(restored.id) }
            }
            if let trial=pendingRestore, let latest=updated.first(where:{ $0.context?.plan == trial }) {
                reserved.insert(latest.id)
            }
            // Keep the first failed check while its series is still live.
            // Never let eviction turn that failed branch into a clean retry.
            var live=Set(updated.compactMap{$0.context?.stamp?.series})
            for run in updated.reversed() {
                if let id=ReviewIssue.failedSeries(run,in:updated),live.remove(id) != nil {
                    reserved.insert(run.id)
                }
            }
            if let index = updated.lastIndex(where:{ !reserved.contains($0.id) }) {
                updated.remove(at:index)
            }
        }
        guard persist(updated) else { return false }
        targets[summary.id] = focus.target
        targets = targets.filter { key,_ in updated.contains { $0.id == key } }
        savedAt = summary.id
        start = nil
        return true
    }
    func annotate(_ id:Date, units:Int, matched:Bool) -> Bool {
        guard !saveError, WorkContext.valid(units), let index = records.firstIndex(where:{ $0.id == id }) else { return false }
        var updated = records
        var info = updated[index].context ?? WorkContext()
        // A baseline amount must remain stable while a linked run relies on it.
        guard updated[index].context?.units == units || (!records.contains(where:{ $0.context?.baseline == id }) &&
            retest?.baseline != id && pendingRestore?.baseline != id) else { return false }
        info.units = units
        info.matched = matched && info.baseline != nil
        updated[index].context = info
        return persist(updated)
    }
    func clearSaved() {
        guard start == nil else { return }
        guard let lease = writer() else { return }
        defer { finish(lease) }
        let storedDecision = store.data(forKey:Self.decisionKey).flatMap { try? JSONDecoder().decode(ManualDecision.self,from:$0) }
        guard unchanged, decision == storedDecision, trialMatchesRecording else { saveError = true; return }
        store.removeObject(forKey:Self.key)
        store.removeObject(forKey:Self.legacy)
        store.removeObject(forKey:Self.decisionKey)
        rememberSources()
        sourceKey = Self.key
        source = nil
        decision = nil
        targets.removeAll()
        records = []
        savedAt = nil
        saveError = false
    }
    private var menuFields = Set<String>()
    private var sleeping = false
    private var screensAsleep = false
    private var sessionActive = true
    private var subscribers = 0
    private struct Demand: Sendable {
        var fields: Set<String>?
        var generation: UInt64 = 0
    }
    private let demand = OSAllocatedUnfairLock(initialState: Demand())
    private var sampling: Task<Void,Never>?

    deinit { sampling?.cancel() }

    func useMenuReading(_ mode:String) {
        let selected = SectionTab.readout(mode)
        menuFields = selected == "icon" ? [] : Set(selected.components(separatedBy:","))
        reconcile()
    }
    func setSystemSleeping(_ sleeping:Bool) {
        guard self.sleeping != sleeping else { return }
        self.sleeping = sleeping
        reconcile()
    }
    func setScreensAsleep(_ asleep:Bool) {
        guard screensAsleep != asleep else { return }
        screensAsleep = asleep
        reconcile()
    }
    func setSessionActive(_ active:Bool) {
        guard sessionActive != active else { return }
        sessionActive = active
        reconcile()
    }
    func attach() { subscribers += 1; reconcile() }
    func detach() { subscribers = max(0, subscribers-1); reconcile() }
    private func reconcile() {
        let visible = sessionActive && !screensAsleep
        guard !paused, !sleeping, start != nil || (visible && (subscribers > 0 || !menuFields.isEmpty)) else {
            if let sampling {
                demand.withLock { $0.generation &+= 1 }
                sampling.cancel()
                self.sampling = nil
                focus.interrupt()
            }
            return
        }
        let selection = start != nil || subscribers > 0 ? nil : menuFields
        demand.withLock {
            if $0.fields != selection {
                $0.fields = selection
                $0.generation &+= 1
            }
        }
        if sampling == nil { startSampling() }
    }
    @Published var paused = false { didSet { reconcile() } }
    @Published var workload = Workload.editing
    private var totals = SessionTotals()
    @Published var start: Date? { didSet { browserStart=nil; if start == nil { retest = nil; recordingStamp=nil }; totals = SessionTotals(); focus.record(start,browser:workload == .browser); reconcile() } }
    var summary: SessionSummary? {
        guard start != nil else { return nil }
        return SessionSummary(totals,workload:workload)
    }
    @Published var span = 60
    @Published private(set) var samples = [Reading]()

    func append(_ reading: Reading) {
        if let start, reading.time >= start || totals.points > 0 { totals.add(reading) }
        // Samples are ordered. Skip expired entries before allocating the next
        // published snapshot, including when the wall clock moves backwards.
        let retained = samples.suffix(900).drop {
            reading.time.timeIntervalSince($0.time) > 900
        }
        guard let last = retained.last, reading.time > last.time else {
            samples = [reading]
            return
        }
        var points = [Reading]()
        points.reserveCapacity(retained.count + 1)
        points.append(contentsOf: retained)
        points.append(reading)
        samples = points
    }

    // A delayed main run loop must not stretch the energy measurement interval.
    // Buffer live samples independently of SwiftUI rendering, never backfill gaps.
    private nonisolated static func stream(_ meter: AppMeter, demand: OSAllocatedUnfairLock<Demand>)
        -> AsyncStream<(UInt64, Counters, AppMeter.Sample?)> {
        AsyncStream(bufferingPolicy: .bufferingNewest(181)) { continuation in
            let producer = Task.detached(priority: .userInitiated) {
                let clock = ContinuousClock()
                var deadline = clock.now
                while !Task.isCancelled {
                    let request = demand.withLock { $0 }
                    let counters = Counters.read(fields: request.fields)
                    // A slow read can outlast the window that requested app data.
                    guard !Task.isCancelled else { break }
                    if demand.withLock({ $0.generation }) == request.generation {
                        let app = request.fields == nil ? meter.capture() : nil
                        if case .terminated = continuation.yield((request.generation, counters, app)) { break }
                    }
                    deadline += .seconds(1)
                    if deadline <= clock.now { deadline = clock.now + .seconds(1) }
                    do { try await clock.sleep(until: deadline, tolerance: .milliseconds(40)) }
                    catch { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    private func startSampling() {
        sampling = Task { [weak self, meter = focus.meter, demand] in
            guard !Task.isCancelled else { return }
            var old: Counters?
            for await (generation, current, app) in Self.stream(meter, demand: demand) {
                // Retain history only for this delivery, never across the next await.
                guard !Task.isCancelled, let self, !self.paused else { return }
                guard demand.withLock({ $0.generation }) == generation else { continue }
                if let app { self.focus.accept(app) }
                self.append(Reading(current, after: old))
                old = current
            }
        }
    }
}

struct LivePanel: View {
    let lang: Lang
    @ObservedObject var history: TrendHistory
    @ObservedObject var focus: AppFocus
    let showHistory: () -> Void
    private let copied = State(initialValue: false)
    private let _position = State<Double?>(initialValue: nil)
    private var position: Double? {
        get { _position.wrappedValue }
        nonmutating set { _position.wrappedValue = newValue }
    }

    private struct TraceSeries {
        let color: Color
        let key: KeyPath<Reading, Double?>
        let label: String?
    }

    // Watts have their own scale. Reuse the chart's time range and break at missing samples.
    private func powerTrend(_ points: [Reading], end: Date, seconds: Double, cursor: Double) -> some View {
        let limit = max(1, ceil(points.compactMap(\.gpuWatts).max() ?? 0))
        return Canvas { context, size in
            var line = Path()
            var last: Date?
            for point in points {
                guard let watts = point.gpuWatts else { last = nil; continue }
                let x = size.width * (1 - end.timeIntervalSince(point.time) / seconds)
                let y = 1 + (size.height - 2) * (1 - watts / limit)
                let target = CGPoint(x:x,y:y)
                if let last, point.time.timeIntervalSince(last) < 2.5 { line.addLine(to:target) }
                else { line.move(to:target) }
                last = point.time
            }
            context.stroke(line,with:.color(.teal),style:StrokeStyle(lineWidth:1.4,lineCap:.round,lineJoin:.round))
            if cursor < 1 {
                context.fill(Path(CGRect(x:cursor * size.width,y:0,width:1,height:size.height)),with:.color(.secondary))
            }
        }
        .frame(width:62,height:16)
        .help(lang.t("GPU 功耗","GPU power") + String(format:" · 0–%.0f W",limit))
    }

    private func graphCeiling(_ peak: Double?, floor: Double, unit: String) -> Double {
        let raw = max(peak ?? 0, floor)
        let step: Double
        if unit == "%" {
            step = raw < 10 ? 1 : 10
        } else if unit == "MB/s" {
            step = raw >= 10 ? 10 : (raw >= 1 ? 1 : 0.1)
        } else if unit == "GB" || unit == "GiB" {
            step = raw >= 32 ? 16 : (raw >= 16 ? 8 : 4)
        } else {
            step = raw >= 1000 ? 1000 : (raw >= 100 ? 100 : (raw >= 10 ? 10 : 1))
        }
        return max(floor, ceil(raw / step) * step)
    }

    private func trace(_ title: String, _ unit: String, _ series: [TraceSeries], _ points: [Reading],
                       floor: Double) -> some View {
        let t = lang.t
        let end = points.last?.time ?? Date()
        let seconds = max(5, min(Double(history.span),end.timeIntervalSince(points.first?.time ?? end)))
        let cursor = position ?? 1
        let values = series.flatMap { s in points.compactMap { $0[keyPath: s.key] } }
        let peak = values.max()
        let waiting = points.count < 2 && !history.paused
        let missing = waiting ? t("采样中…","Sampling…") : t("暂无读数","No reading")
        let ceiling = graphCeiling(peak, floor: floor, unit: unit)
        func pointX(_ date: Date) -> Double {
            min(1, max(0, 1 - end.timeIntervalSince(date) / seconds))
        }
        func value(at cursor: Double, for s: TraceSeries) -> Double? {
            let nearest = points.min {
                abs(pointX($0.time) - cursor) < abs(pointX($1.time) - cursor)
            }
            guard let nearest, abs(pointX(nearest.time) - cursor) * seconds < 0.8 else { return nil }
            return nearest[keyPath: s.key]
        }
        func format(_ v: Double?) -> String {
            v.map { String(format: "%.1f", $0) + " " + unit } ?? "—"
        }
        let gpu = series.first?.key == \Reading.gpuUsage
        let extra = gpu ? value(at:cursor,for:TraceSeries(color:.purple,key:\.gpuWatts,label:nil))
            .map { String(format:"%.1f W",$0) } : nil
        let scope = gpu && GPUActivity.usesResidency ? "Intel" : t("整机","System")
        let peakSummary = series.map { s in
            let value = points.compactMap { $0[keyPath: s.key] }.max()
            return (s.label.map { $0 + " " } ?? "") + format(value)
        }.joined(separator: " · ")
        let valueSummary = series.map { s in
            let name: String
            switch s.label {
            case "↓": name = t("下载 ", "down ")
            case "↑": name = t("上传 ", "up ")
            case let label?: name = label + " "
            case nil: name = ""
            }
            let sample = value(at: cursor, for: s)
            return name + (sample == nil ? missing : format(sample))
        }.joined(separator: t("，", ", "))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName:series.count>1 ? "arrow.up.arrow.down" : unit=="GB" ? "memorychip" : title.contains("CPU") ? "cpu" : "square.3.layers.3d")
                    .foregroundStyle(series[0].color)
                Text(title).fontWeight(.semibold)
                Text(scope).font(.caption).foregroundStyle(.secondary)
                if let extra {
                    HStack(spacing:5) {
                        ViewThatFits(in: .horizontal) {
                            powerTrend(points,end:end,seconds:seconds,cursor:cursor)
                            Color.clear.frame(width: 0, height: 0)
                        }
                        Text(extra).monospacedDigit().font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                Spacer(minLength:2)
                ForEach(series.indices, id: \.self) { i in
                    let s = series[i]
                    HStack(spacing: 4) {
                        if let label = s.label {
                            Image(systemName: label == "↓" ? "arrow.down" : "arrow.up")
                                .font(.callout.weight(.bold)).foregroundStyle(s.color)
                        }
                        Text(format(value(at: cursor, for: s)))
                            .font(.system(size: series.count > 1 ? 15 : 18, weight: .semibold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            HStack(spacing: 7) {
                if peak != nil {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(ceiling.formatted(.number.precision(.fractionLength(0...1))))
                        Spacer()
                        Text("0")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Canvas { context, size in
                    let height = size.height - 8
                    for level in [0.0, 0.5, 1.0] where peak != nil {
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: 4 + height * level))
                        line.addLine(to: CGPoint(x: size.width, y: 4 + height * level))
                        context.stroke(line, with: .color(.secondary.opacity(0.20)), lineWidth: 0.7)
                    }
                    for s in series {
                        var path = Path()
                        var previousX: Double?
                        var previousY: Double?
                        for point in points {
                            guard let reading = point[keyPath: s.key] else { previousX = nil; continue }
                            let x = pointX(point.time)
                            let y = 4 + height * (1 - min(1, max(0, reading / ceiling)))
                            let xy = CGPoint(x: size.width * x, y: y)
                            if let previousX,let previousY,(x-previousX)*seconds<2.5 {
                                path.addLine(to:xy)
                                if s.label != "↑" {
                                    var area=Path()
                                    area.move(to:CGPoint(x:previousX*size.width,y:previousY))
                                    area.addLine(to:xy)
                                    area.addLine(to:CGPoint(x:xy.x,y:size.height))
                                    area.addLine(to:CGPoint(x:previousX*size.width,y:size.height))
                                    area.closeSubpath()
                                    context.fill(area,with:.linearGradient(Gradient(colors:[s.color.opacity(0.26),s.color.opacity(0.015)]),
                                        startPoint:CGPoint(x:0,y:0),endPoint:CGPoint(x:0,y:size.height)))
                                }
                            }
                            else { path.move(to: xy) }
                            previousY=y
                            previousX = x
                        }
                        context.stroke(path, with: .color(s.color), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round,dash:s.label=="↑" ? [4,3] : []))
                    }
                    if cursor < 1 {
                        let rect = CGRect(x: size.width * cursor, y: 0, width: 1, height: size.height)
                        context.fill(Path(rect), with: .color(.secondary))
                    }
                    for s in series {
                        guard let reading = value(at: cursor, for: s) else { continue }
                        let y = 4 + height * (1 - min(1, max(0, reading / ceiling)))
                        let rect = CGRect(x: size.width * cursor - 3, y: y - 3, width: 6, height: 6)
                        context.fill(Path(ellipseIn: rect), with: .color(s.color))
                    }
                }
                .frame(height: 86).padding(.horizontal, 3)
                .overlay {
                    if peak == nil {
                        Label(missing, systemImage: waiting ? "clock" : "minus.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .overlay(GeometryReader { proxy in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { event in
                        switch event {
                        case .active(let p): position = min(1, max(0, (p.x-3)/max(1,proxy.size.width-6)))
                        case .ended: position = nil
                        }
                    }
                })
            }.frame(height: 86)
        }.padding(16).frame(maxWidth:.infinity)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(title)
            .accessibilityValue(valueSummary + (peak == nil ? "" : t("，峰值 ",", peak ") + peakSummary) + (extra.map { ", " + $0 } ?? ""))
            .accessibilityHint(t("向上或向下按秒查看，回到末尾显示最新值。","Adjust in one-second steps. Return to the end for live data."))
            .accessibilityAdjustableAction { direction in
                let step = 1.0 / seconds
                switch direction {
                case .increment: position = cursor + step >= 1 ? nil : cursor + step
                case .decrement: position = max(0,cursor - step)
                @unknown default: break
                }
            }
    }

    private func memoryPanel(_ points: [Reading], unified: Bool) -> some View {
        let t = lang.t
        let samples = points.compactMap(\.graphics)
        let available = samples.filter { $0.sharedBytes != nil }.count
        let pressure = points.last?.graphics?.pressure ?? .unknown
        let warnings = samples.filter { $0.pressure == .warning || $0.pressure == .critical }.count
        let latestRam = points.last?.ramUsedGiB
        let totalRam = points.last?.ramTotalGiB ?? Double(ProcessInfo.processInfo.physicalMemory >> 30)
        let color: Color = switch pressure {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        case .unknown: .secondary
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Label(pressure.message(lang), systemImage: pressure == .normal ? "checkmark.circle.fill" :
                        pressure == .unknown ? "questionmark.circle" : "exclamationmark.triangle.fill")
                    .foregroundStyle(color).font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let used = latestRam {
                    Text((unified ? t("统一内存 ", "Unified memory ") : t("内存 ", "RAM ")) +
                         String(format: "%.1f / %.0f GB", used, totalRam))
                        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            DisclosureGroup(t("采样详情","Sample details")) {
                if !unified && available == 0 {
                    Text(t("驱动未上报共享显存读数；GPU 使用率由驱动单独报告。",
                           "No shared GPU memory from the driver; GPU usage is reported separately."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Text(t("核显 \(available) 个读数 · 压力偏高 \(warnings) 次",
                       "\(available) GPU samples · \(warnings) elevated"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
                Button(copied.wrappedValue ? t("已复制","Copied") : t("复制采样","Copy samples")) {
                    if let data = try? GraphicsMemory.jsonLines(samples) {
                        copyToClipboard(data)
                        copied.wrappedValue = true
                    }
                }.controlSize(.small).disabled(samples.isEmpty)
            }
        }
        .task(id: copied.wrappedValue) {
            guard copied.wrappedValue else { return }
            try? await Task.sleep(for:.seconds(2))
            if !Task.isCancelled { copied.wrappedValue = false }
        }
    }

    @State private var showMemory=false
    private var rangeMenu: some View {
        let t = lang.t
        let current = switch history.span {
        case 60: t("1 分钟", "1 min")
        case 300: t("5 分钟", "5 min")
        case 900: t("15 分钟", "15 min")
        default: "\(history.span) s"
        }
        return Menu {
            Button { history.span = 60; position = nil } label: {
                Label(t("1 分钟", "1 min"), systemImage: history.span == 60 ? "checkmark" : "clock")
            }
            Button { history.span = 300; position = nil } label: {
                Label(t("5 分钟", "5 min"), systemImage: history.span == 300 ? "checkmark" : "clock")
            }
            Button { history.span = 900; position = nil } label: {
                Label(t("15 分钟", "15 min"), systemImage: history.span == 900 ? "checkmark" : "clock")
            }
        } label: {
            Text(current)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel(t("时间范围", "Time range"))
        .accessibilityValue(current)
    }

    private var pauseButton: some View {
        let t = lang.t
        return Button { history.paused.toggle(); position = nil } label: {
            Label(history.paused ? t("继续", "Resume") : t("暂停", "Pause"),
                  systemImage: history.paused ? "play.fill" : "pause.fill")
        }.buttonStyle(.bordered).help(t("停止或恢复实时采样","Pause or resume sampling"))
    }

    @ViewBuilder private var appSummary: some View {
        let t = lang.t
        if let target = focus.target {
            if focus.ended {
                Label(t("所选应用已退出或不可读；全局图继续更新。", "Selected app closed or unreadable; global charts keep updating."),
                      systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if focus.unavailable {
                Label(t("所选应用读数不可用；全局图继续更新。", "Selected app counters unavailable; global charts keep updating."),
                      systemImage: "questionmark.circle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let last = focus.livePoint, abs(last.id.timeIntervalSinceNow) < 2.5 {
                let seconds = max(last.seconds, 0.001)
                VStack(alignment: .leading, spacing: 3) {
                    Label(target.name, systemImage: "app.dashed").font(.caption.weight(.semibold)).lineLimit(1)
                    let cpu = String(format: "CPU %.1f%%", last.cpu)
                    let memory = String(format: t("内存 %.1f MiB", "RAM %.1f MiB"), last.memory)
                    let disk = String(format: t("磁盘 %.1f / %.1f MB/s", "Disk %.1f / %.1f MB/s"),
                                      last.read / seconds, last.written / seconds)
                    Text([cpu, memory, disk].joined(separator: " · "))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(t("等待所选应用读数…", "Waiting for selected-app readings…"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        let t = lang.t
        let end = history.samples.last?.time ?? Date()
        let points = history.samples.filter { end.timeIntervalSince($0.time) <= Double(history.span) }
        let isAppleSilicon = !XeHost.current.isIntel
        let totalRamFloor = max(8.0, Double(ProcessInfo.processInfo.physicalMemory >> 30))
        let status = position.map {
            end.addingTimeInterval(($0-1)*max(5,end.timeIntervalSince(points.first?.time ?? end))).formatted(date:.omitted,time:.standard)
        } ?? (history.paused ? t("已暂停","Paused") : t("每秒更新","Every second"))
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:15) {
                Text(t("实时监控","Live metrics")).font(.system(size:16,weight:.semibold))
                Spacer()
                AppFilterMenu(lang:lang,history:history,focus:focus)
                rangeMenu
                pauseButton
                Button {
                    if history.start != nil { history.save() } else { history.begin(history.workload) }
                } label: {
                    HStack(spacing:5) {
                        Image(systemName:history.start==nil ? "circle.fill" : "stop.fill").foregroundStyle(.red)
                        Text(history.start==nil ? t("录制","Record") : t("保存","Save"))
                    }
                }.disabled(history.start==nil ? history.paused || history.saveError : history.summary==nil || history.saveError)
                Button(action:showHistory) {
                    Image(systemName:"clock.arrow.circlepath").frame(width:22,height:22)
                }
                .buttonStyle(.borderless)
                .help(t("历史记录与管理","Session history"))
                .accessibilityLabel(t("历史记录与管理","Session history"))
            }.padding(.horizontal,18).frame(height:56)
            Divider()
            VStack(spacing:0) {
                HStack(spacing:0) {
                trace("CPU", "%",
                      [TraceSeries(color: .blue, key: \.cpu, label: nil)], points, floor: 10)
                Divider().frame(width:1)
                trace(GPUActivity.title(lang), "%",
                      [TraceSeries(color: .purple, key: \.gpuUsage, label: nil)], points, floor: 2)
                    .help(GPUActivity.usesResidency
                        ? t("Intel 核显未处于深度休眠的时间占比，不含独显。","Time the Intel GPU spent outside RC6 deep sleep. Excludes the discrete GPU.")
                        : t("驱动报告的 GPU 使用率。功耗为采样区间的平均值。","Driver-reported GPU utilization. Power is averaged over the sample interval."))
                }
                Divider()
                HStack(spacing:0) {
                trace(t("内存","RAM"), "GB",
                      [TraceSeries(color: .teal, key: \.ramUsedGiB, label: nil)], points, floor: totalRamFloor)
                Divider().frame(width:1)
                trace(t("网络","Network"), "MB/s",
                      [TraceSeries(color: .blue, key: \.downMBps, label: "↓"),
                       TraceSeries(color: .orange, key: \.upMBps, label: "↑")], points, floor: 1)
                }
            }.fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if let first = points.first {
                    Text(first.time.formatted(date:.omitted,time:.standard)+" – "+end.formatted(date:.omitted,time:.standard))
                } else {
                    Text(history.paused ? t("暂无采样","No samples") : t("等待首次采样","Waiting for samples"))
                }
                Spacer()
                Text(status)
                Divider().frame(height: 13).padding(.horizontal, 4)
                Button { showMemory=true } label:{
                    Label(t("内存压力","Memory pressure"),systemImage:"info.circle")
                }.buttonStyle(.plain).help(t("查看内存压力和采样","Memory pressure and samples"))
            }.font(.callout).foregroundStyle(.secondary).monospacedDigit().padding(.horizontal,18).frame(height:36)
            if focus.target != nil { appSummary.padding(16) }
        }.xeCardSurface(inset:0)
        .popover(isPresented:$showMemory) { memoryPanel(points,unified:isAppleSilicon).padding().frame(width:400) }
    }
}
