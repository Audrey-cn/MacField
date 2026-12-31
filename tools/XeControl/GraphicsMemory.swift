import Foundation
import IOKit
import Darwin

// kern.memorystatus_vm_pressure_level returns dispatch values, not the kernel enum.
enum MemoryLevel: String, Codable, Sendable {
    case normal, warning, critical, unknown

    init(dispatch: UInt32?) {
        switch dispatch {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    func message(_ lang: Lang) -> String {
        switch self {
        case .normal: lang.t("系统内存压力正常", "System memory pressure is normal")
        case .warning: lang.t("系统内存紧张，建议减少并行任务", "Memory pressure is rising. Reduce concurrent work.")
        case .critical: lang.t("系统内存压力很高，请先暂停重负载", "Critical memory pressure. Pause heavy workloads.")
        case .unknown: lang.t("无法确认系统内存压力", "System memory pressure unavailable")
        }
    }
}

struct GraphicsMemory: Codable, Sendable {
    let time: Date
    let pressure: MemoryLevel
    let sharedBytes, mappedBytes, gpuPercent: UInt64?

    // Report exactly one Intel accelerator. Never add overlapping counters or
    // substitute Metal's per-process allocation for driver-wide memory usage.
    init(time: Date, pressure: MemoryLevel, statistics: [String: Any]?) {
        self.time = time
        self.pressure = pressure
        func number(_ key: String) -> UInt64? {
            guard let n = statistics?[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let value = UInt64(n.stringValue), value <= Int64.max else { return nil }
            return value
        }
        sharedBytes = number("inUseSysMemoryBytes")
        // AppleIntelTGLGraphics publishes gartUsedBytes as a signed 32-bit OSNumber
        // (wrapping negative above 2 GiB and modulo 4 GiB), while gartSizeBytes and
        // gartFreeBytes are full 64-bit counters whose difference matches gartUsedBytes
        // byte-for-byte below 2 GiB and stays exact up to the full 16 GiB GART.
        if statistics?["gartSizeBytes"] == nil && statistics?["gartFreeBytes"] == nil {
            // Older drivers may expose only a direct, nonnegative counter.
            mappedBytes = number("gartUsedBytes")
        } else if let size = number("gartSizeBytes"), size > 0,
                  let free = number("gartFreeBytes"), free <= size {
            mappedBytes = size - free
        } else {
            // A partial or inconsistent pair leaves the high bits unknown.
            // Falling back to the low word could turn 4 GiB into zero.
            mappedBytes = nil
        }
        gpuPercent = number("Device Utilization %").flatMap { $0 <= 100 ? $0 : nil }
    }

    static func intelStatistics() -> [String: Any]? {
        guard XeHost.current.isIntel else { return nil }
        return statistics("IntelAccelerator")
    }

    private static func statistics(_ name: String) -> [String:Any]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let extra = IOIteratorNext(iterator)
        if extra != 0 { IOObjectRelease(extra); return nil }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                    kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
    }

    static func read() -> Self {
        var level: UInt32 = 0
        var count = MemoryLayout.size(ofValue: level)
        let ok = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &count, nil, 0) == 0 && count == 4
        return Self(time: Date(), pressure: MemoryLevel(dispatch: ok ? level : nil), statistics: XeHost.current.isIntel ? intelStatistics() : statistics("AGXAccelerator").map { $0.filter { $0.key == "Device Utilization %" } })
    }

    static func jsonLines(_ samples: [Self]) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try samples.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
    }
}

// Aggregate Intel driver statistics only. Units and counter semantics can
// vary with the driver. This never establishes VCS0 submission or retirement.
struct VideoObservation: Codable, Sendable {
    enum State:String, Codable { case unavailable, interrupted, changed, steady }
    struct Point:Sendable {
        let date:Date
        let contexts,finish,swap:UInt64
        init?(_ stats:[String:Any]?,at date:Date) {
            func field(_ key:String) -> UInt64? {
                guard let n = stats?[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let x = UInt64(n.stringValue), x <= Int64.max else { return nil }
                return x
            }
            guard let contexts = field("contextVideoCount"), let finish = field("finishVideoWaitTime"),
                  let swap = field("swapCompleteVideoWaitTime") else { return nil }
            self.date = date; self.contexts = contexts; self.finish = finish; self.swap = swap
        }
    }
    let state:State
    let samples:Int
    let peakContexts,finishChange,swapChange:UInt64?
    let frameCompletion:String
    let duration:Double?
    init(_ points:[Point?]) {
        let values = points.compactMap { $0 }
        samples = values.count
        frameCompletion = "unknown"
        guard let first = values.first, let last = values.last, samples == points.count, samples >= 2,
              zip(values,values.dropFirst()).allSatisfy({ a,b in
                  let elapsed = b.date.timeIntervalSince(a.date)
                  return elapsed >= 0.2 && elapsed <= 1.25 && a.finish <= b.finish && a.swap <= b.swap
              }) else {
            state = values.isEmpty ? .unavailable : .interrupted
            peakContexts = nil; finishChange = nil; swapChange = nil; duration = nil
            return
        }
        duration = last.date.timeIntervalSince(first.date)
        peakContexts = values.map(\.contexts).max()
        finishChange = last.finish-first.finish
        swapChange = last.swap-first.swap
        state = values.contains { $0.contexts != first.contexts || $0.finish != first.finish || $0.swap != first.swap } ? .changed : .steady
    }
    static func measure() -> Self {
        var points = [Point?]()
        for index in 0...12 {
            if index != 0 { Thread.sleep(forTimeInterval:0.5) }
            if Task.isCancelled { break }
            let stats = GraphicsMemory.intelStatistics()
            points.append(Point(stats,at:Date()))
            if index == 0 && stats == nil { break }
        }
        return Self(points)
    }
    func message(_ l:Lang) -> String {
        guard XeHost.current.isIntel else { return l.t("本机使用 macOS 视频服务。","Video processing is managed by macOS.") }
        return switch state {
        case .unavailable: l.t("没有可用的视频计数。请先确认 Intel 图形驱动和读数支持。","Video counters unavailable. Check Intel driver and counter support.")
        case .interrupted: l.t("读数有缺口或计数回退。请在唤醒后重新观察。","Counter gap or reset. Repeat after wake.")
        case .changed: l.t("观察到驱动视频计数变化，无法确定来自哪一帧或哪个应用。","Video counters changed. Individual frames and apps cannot be identified.")
        case .steady: l.t("观察期间计数没有变化，无法判断视频任务是否完成。","No change during observation. Frame completion remains unknown.")
        }
    }
}

// Keep the raw driver percentage intact in vram-sample. These independent
// counters are differenced only across consecutive points of one live chart.
enum GPUPoint: Sendable {
    case residency(rc0: Int64, rc1: Int64, rc6: Int64)
    case energy(Int64, joulesPerUnit: Double)
    case missingResidency

    func reading(after old: Self?, seconds: Double) -> Double? {
        guard (0.25..<2.5).contains(seconds) else { return nil }
        switch (self, old) {
        case let (.residency(a,b,c), .residency(x,y,z)):
            guard x >= 0, y >= 0, z >= 0, a >= x, b >= y, c >= z else { return nil }
            let awake = Double(a-x) + Double(b-y)
            let total = awake + Double(c-z)
            return total > 0 ? 100 * awake / total : nil
        case let (.energy(e,scale), .energy(base,oldScale)):
            guard base >= 0, e >= base, scale == oldScale, scale > 0, scale.isFinite else { return nil }
            return Double(e-base) * scale / seconds
        default: return nil
        }
    }
}

enum GPUActivity {
    static func title(_ lang:Lang) -> String {
        if !XeHost.current.isIntel { return "GPU" }
        return usesResidency ? lang.t("核显活跃", "iGPU awake") : "Intel GPU"
    }

    static var usesResidency: Bool { XeHost.current.isIntel && reader != nil }
    private static let reader = Reader(intel: XeHost.current.isIntel)

    static func sample() -> GPUPoint? {
        guard let reader else { return nil }
        return reader.samplePoint() ?? (XeHost.current.isIntel ? .missingResidency : nil)
    }

    private final class Reader: @unchecked Sendable {
        private typealias Copy = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
        private typealias Subscribe = @convention(c) (UnsafeRawPointer?, CFDictionary, UnsafeMutablePointer<Unmanaged<CFDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
        private typealias Sample = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
        private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
        private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64

        private let subscription: CFTypeRef
        private let channels: CFDictionary
        private let sample: Sample
        private let name: Label
        private let unit: Label
        private let value: Value
        private let lock = NSLock()
        private let intel: Bool

        init?(intel: Bool) {
            // Keep the library loaded for the lifetime of the process-wide subscription.
            guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL) else { return nil }
            func symbol<T>(_ key: String, _: T.Type) -> T? {
                guard let address = dlsym(library, key) else { return nil }
                return unsafeBitCast(address, to: T.self)
            }
            guard let copy = symbol("IOReportCopyChannelsInGroup", Copy.self),
                  let subscribe = symbol("IOReportCreateSubscription", Subscribe.self),
                  let sample = symbol("IOReportCreateSamples", Sample.self),
                  let name = symbol("IOReportChannelGetChannelName", Label.self),
                  let unit = symbol("IOReportChannelGetUnitLabel", Label.self),
                  let value = symbol("IOReportSimpleGetIntegerValue", Value.self),
                  let selection = copy((intel ? "GPU C-States" : "Energy Model") as CFString,
                                       nil, 0, 0, 0)?.takeRetainedValue(),
                  let rows = (selection as NSDictionary)["IOReportChannels"] as? [NSDictionary]
            else { return nil }
            let keys: Set<String> = intel ? ["RC0","RC1","RC6"] : ["GPU Energy"]
            let gpu = rows.filter { row in
                guard let key = name(row as CFDictionary)?.takeUnretainedValue() as String?, keys.contains(key)
                    else { return false }
                return !intel || (row["DriverName"] as? String)?.hasPrefix("AppleIntelFramebufferController") == true
            }
            guard gpu.count == keys.count, let id = gpu.first?["DriverID"] as? NSNumber,
                  gpu.allSatisfy({ $0["DriverID"] as? NSNumber == id }) else { return nil }
            self.intel = intel
            guard let selected = (selection as NSDictionary).mutableCopy() as? NSMutableDictionary else { return nil }
            selected["IOReportChannels"] = gpu
            var subscribed: Unmanaged<CFDictionary>?
            guard let subscription = subscribe(nil, selected as CFDictionary, &subscribed, 0, nil)?.takeRetainedValue(),
                  let channels = subscribed?.takeRetainedValue() else { return nil }
            self.subscription = subscription
            self.channels = channels
            self.sample = sample
            self.name = name
            self.unit = unit
            self.value = value
        }

        func samplePoint() -> GPUPoint? {
            lock.lock()
            defer { lock.unlock() }
            guard let data = sample(subscription, channels, nil)?.takeRetainedValue(),
                  let rows = (data as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
            if intel {
                var ticks = [String:Int64]()
                for row in rows {
                    let channel = row as CFDictionary
                    guard let key = name(channel)?.takeUnretainedValue() as String? else { return nil }
                    ticks[key] = value(channel,0)
                }
                guard let rc0 = ticks["RC0"], let rc1 = ticks["RC1"], let rc6 = ticks["RC6"] else { return nil }
                return .residency(rc0:rc0,rc1:rc1,rc6:rc6)
            }
            guard rows.count == 1, let row = rows.first else { return nil }
            let channel = row as CFDictionary
            guard name(channel)?.takeUnretainedValue() as String? == "GPU Energy",
                  let label = unit(channel)?.takeUnretainedValue() as String? else { return nil }
            let joulesPerUnit: Double
            switch label {
            case "nJ": joulesPerUnit = 1e-9
            case "uJ", "µJ": joulesPerUnit = 1e-6
            case "mJ": joulesPerUnit = 1e-3
            case "J": joulesPerUnit = 1
            default: return nil
            }
            let energy = value(channel, 0)
            guard energy >= 0 else { return nil }
            return .energy(energy,joulesPerUnit:joulesPerUnit)
        }
    }
}
