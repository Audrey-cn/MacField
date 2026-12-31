import CoreGraphics
import Foundation
import IOKit
import IOKit.i2c

enum VolumeVCP: UInt8, Sendable {
    case volume = 0x62, mute = 0x8d, brightness = 0x10, contrast = 0x12

    struct Reading: Equatable, Sendable {
        let value, maximum: Int
        var percent: Int { (value * 100 + maximum / 2) / maximum }
    }

    func packet(_ value: Int? = nil) -> [UInt8] {
        var data: [UInt8] = [0x51, 0x82, 1, rawValue]
        if let value {
            data[1] = 0x84
            data[2] = 3
            data += [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
        }
        data.append(data.reduce(0x6e, ^))
        return data
    }

    func unsupported(_ data: [UInt8]) -> Bool {
        data.count == 11 && data.prefix(6) == [0x6e, 0x88, 2, 1, rawValue, 0] && data.reduce(0x50, ^) == 0
    }

    func parse(_ data: [UInt8]) -> Reading? {
        guard data.count == 11, data.prefix(6) == [0x6e, 0x88, 2, 0, rawValue, 0],
              data.reduce(0x50, ^) == 0 else { return nil }
        let maximum = Int(data[6]) * 256 + Int(data[7])
        let value = Int(data[8]) * 256 + Int(data[9])
        guard maximum > 0, value <= maximum,
              self != .mute || (value == 1 || value == 2) && maximum >= 2 else { return nil }
        return Reading(value: value, maximum: maximum)
    }

    func target(_ reading: Reading, delta: Int) -> Int {
        if self == .mute { return reading.value == 1 ? 2 : 1 }
        let step = max(1, (reading.maximum * Int(min(delta.magnitude, 100)) + 50) / 100)
        return min(reading.maximum, max(0, reading.value + (delta < 0 ? -step : step)))
    }
}

private func registryID(_ service: io_service_t) -> UInt64 {
    var id: UInt64 = 0
    return IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? id : 0
}

struct VolumeDisplay: Equatable, Sendable {
    let id, vendor, model, serial: UInt32
    let frame: UInt64
    let edid: Data?
    var connector: String? = nil

    private typealias Info = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private static let info: Info? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary") else { return nil }
        return unsafeBitCast(symbol, to: Info.self)
    }()

    private static func display(_ id: UInt32) -> Self {
        #if arch(x86_64)
        typealias Port = @convention(c) (UInt32) -> io_service_t
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayIOServicePort")
        let service = symbol.map { unsafeBitCast($0, to: Port.self)(id) } ?? 0
        let frame = service != 0 && IOObjectConformsTo(service, "IOFramebuffer") != 0 ? registryID(service) : 0
        #else
        let frame: UInt64 = 0
        #endif
        let details = info?(id)?.takeRetainedValue() as? [String: Any]
        let physical = (details?["kCGDisplayID"] as? NSNumber)?.uint32Value == id &&
            details?["kCGDisplayIsVirtualDevice"] as? Bool != true &&
            details?["kCGDisplayIsAirPlay"] as? Bool != true
        let edid = (details?["IODisplayEDIDOriginal"] ?? details?["IODisplayEDID"]) as? Data
        let identity = Self(id: id, vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                    serial: CGDisplaySerialNumber(id), frame: frame, edid: physical ? edid : nil)
        #if arch(arm64)
        var result = identity
        // On Apple silicon EDID can be absent. Match the framebuffer to the DCP AV pipe.
        if physical, let path = details?["IODisplayLocation"] as? String {
            let node = IORegistryEntryFromPath(kIOMainPortDefault, path)
            if node != 0 {
                defer { IOObjectRelease(node) }
                let attributes = IORegistryEntryCreateCFProperty(node, "DisplayAttributes" as CFString, nil, 0)?
                    .takeRetainedValue() as? [String: Any]
                let product = attributes?["ProductAttributes"] as? [String: Any]
                let pipe = path.split(separator: "/").dropLast().last?.split(separator: "@").first
                if let pipe, !pipe.isEmpty,
                   (product?["LegacyManufacturerID"] as? NSNumber)?.uint32Value == result.vendor,
                   (product?["ProductID"] as? NSNumber)?.uint32Value == result.model,
                   ((product?["SerialNumber"] as? NSNumber)?.uint32Value ?? 0) == result.serial {
                    result.connector = String(pipe)
                }
            }
        }
        return result
        #else
        return identity
        #endif
    }

    static func current(_ id: UInt32) -> Self? {
        var ids = [UInt32](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count < ids.count, ids.prefix(Int(count)).contains(id),
              CGDisplayIsActive(id) != 0, CGDisplayIsBuiltin(id) == 0,
              CGDisplayIsInMirrorSet(id) == 0 else { return nil }
        let screens = ids.prefix(Int(count)).map(display)
        guard let selected = screens.first(where: { $0.id == id }), (selected.edid?.count ?? 0) >= 128 || selected.connector != nil, selected.vendor != 0, selected.model != 0,
              selected.vendor != 0x5845 || selected.model != 3,
              selected.unique(in: screens) else { return nil }
        return selected
    }

    func unique(in screens: [Self]) -> Bool {
        #if arch(x86_64)
        return frame != 0 && screens.filter { $0.frame == frame }.count == 1
        #else
        if let connector { return screens.filter { $0.connector == connector }.count == 1 }
        return screens.filter { $0.vendor == vendor && $0.model == model && $0.serial == serial }.count == 1
        #endif
    }
}

private final class VolumeBus {
    let service: io_service_t
    let id: UInt64
    init(_ service: io_service_t) {
        self.service = service
        id = registryID(service)
    }
    deinit { IOObjectRelease(service) }
    #if arch(x86_64)
    static func buses(_ display: VolumeDisplay) -> [VolumeBus] {
        let frame = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(display.frame))
        guard frame != 0 else { return [] }
        defer { IOObjectRelease(frame) }
        var count: IOItemCount = 0
        guard IOFBGetI2CInterfaceCount(frame, &count) == KERN_SUCCESS else { return [] }
        var result: [VolumeBus] = []
        for index in 0..<count {
            var service: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(frame, index, &service) == KERN_SUCCESS, service != 0 else { continue }
            let bus = VolumeBus(service)
            if bus.id != 0 { result.append(bus) }
        }
        return result
    }

    func exchange(_ feature: VolumeVCP, value: Int? = nil) -> [UInt8]? {
        let packet = feature.packet(value)
        let read = value == nil
        var connection: IOI2CConnectRef?
        guard IOI2CInterfaceOpen(service, 0, &connection) == KERN_SUCCESS, let connection else { return nil }
        defer { IOI2CInterfaceClose(connection, 0) }
        let types = IORegistryEntryCreateCFProperty(service, kIOI2CTransactionTypesKey as CFString, nil, 0)?
            .takeRetainedValue() as? NSNumber
        let mask = types?.uint32Value ?? 6
        guard mask & 2 != 0 else { return nil }
        var units = mach_timebase_info_data_t()
        guard mach_timebase_info(&units) == KERN_SUCCESS, units.numer != 0, units.denom != 0 else { return nil }
        var response = [UInt8](repeating: 0, count: 11)
        var request = IOI2CRequest()
        request.sendAddress = 0x6e
        request.sendTransactionType = UInt32(kIOI2CSimpleTransactionType)
        request.sendBytes = UInt32(packet.count)
        if read {
            request.replyAddress = 0x6f
            request.replyTransactionType = UInt32(kIOI2CSimpleTransactionType)
            request.replyBytes = UInt32(response.count)
            request.minReplyDelay = (40_000_000 * UInt64(units.denom) + UInt64(units.numer) - 1) / UInt64(units.numer)
        }
        let attempts = read && mask & 4 != 0 ? 2 : 1
        for attempt in 0..<attempts {
            if attempt == 1 {
                usleep(30_000)
                request.replyTransactionType = UInt32(kIOI2CDDCciReplyTransactionType)
                request.replyBytes = UInt32(response.count)
                request.result = 0
                response = [UInt8](repeating: 0, count: 11)
            }
            let status = packet.withUnsafeBytes { send in
                response.withUnsafeMutableBytes { reply in
                    request.sendBuffer = vm_address_t(UInt(bitPattern: send.baseAddress))
                    if read { request.replyBuffer = vm_address_t(UInt(bitPattern: reply.baseAddress)) }
                    return IOI2CSendRequest(connection, 0, &request)
                }
            }
            guard status == KERN_SUCCESS, request.result == KERN_SUCCESS else { continue }
            if !read { return [] }
            if request.replyBytes == response.count,
               feature.parse(response) != nil || feature.unsupported(response) { return response }
        }
        return nil
    }
    #else
    // Identify the proxy through its own display's registry ancestry.
    private static func matches(_ proxy: io_service_t, _ display: VolumeDisplay) -> Bool {
        var entry = proxy
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<8 {
            if let pipe = display.connector {
                var name = [CChar](repeating:0,count:128)
                if IORegistryEntryGetName(entry, &name) == KERN_SUCCESS,
                   String(decoding:name.prefix { $0 != 0 }.map { UInt8(bitPattern:$0) }, as:UTF8.self)
                    .hasPrefix(pipe + ":dcpav-service-epic:") { return true }
            }
            let attributes = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, nil, 0)?
                .takeRetainedValue() as? [String: Any]
            if display.connector == nil, let product = attributes?["ProductAttributes"] as? [String: Any] {
                return (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value == display.vendor &&
                    (product["ProductID"] as? NSNumber)?.uint32Value == display.model &&
                    (product["SerialNumber"] as? NSNumber)?.uint32Value == display.serial
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
            IOObjectRelease(entry)
            entry = parent
        }
        return false
    }

    static func buses(_ display: VolumeDisplay) -> [VolumeBus] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"),
                                           &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [VolumeBus] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            let bus = VolumeBus(service)
            let location = IORegistryEntryCreateCFProperty(service, "Location" as CFString, nil, 0)?
                .takeRetainedValue() as? String
            if bus.id != 0, location == "External", matches(service, display) { result.append(bus) }
        }
        return IOIteratorIsValid(iterator) != 0 && result.count == 1 ? result : []
    }

    func exchange(_ feature: VolumeVCP, value: Int? = nil) -> [UInt8]? {
        typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
        typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
        let library = UnsafeMutableRawPointer(bitPattern: -2)
        guard let create = dlsym(library, "IOAVServiceCreateWithService"),
              let write = dlsym(library, "IOAVServiceWriteI2C"),
              let receive = dlsym(library, "IOAVServiceReadI2C"),
              let av = unsafeBitCast(create, to: Create.self)(nil, service)?.takeRetainedValue() else { return nil }
        var payload = Array(feature.packet(value).dropFirst())
        let status = payload.withUnsafeMutableBytes {
            unsafeBitCast(write, to: Transfer.self)(av, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
        }
        guard status == KERN_SUCCESS else { return nil }
        guard value == nil else { return [] }
        usleep(50_000)
        var response = [UInt8](repeating: 0, count: 11)
        let result = response.withUnsafeMutableBytes {
            unsafeBitCast(receive, to: Transfer.self)(av, 0x37, 0, $0.baseAddress!, UInt32($0.count))
        }
        return result == KERN_SUCCESS ? response : nil
    }
    #endif
}

enum VolumeError: Error, Equatable {
    case unavailable, unsupported, changed, unconfirmed
    case noMute(UInt64), noSavedVolume
}

extension VolumeVCP {
    // Revalidate the route and the original reading before issuing a single Set.
    func change(_ initial: Reading, to target: Int, stable: () -> Bool,
                read: () -> Reading?, write: (Int) -> Bool) throws -> Reading {
        guard stable(), read() == initial, stable() else { throw VolumeError.changed }
        if target == initial.value { return initial }
        guard write(target) else { throw VolumeError.unconfirmed }
        for _ in 0..<3 {
            usleep(100_000)
            guard stable(), let value = read(), value.maximum == initial.maximum, stable()
            else { throw VolumeError.unconfirmed }
            if value.value == target { return value }
        }
        throw VolumeError.unconfirmed
    }
}

extension VolumeDisplay {
    struct Sample: Equatable, Sendable {
        let endpoint: UInt64
        let reading: VolumeVCP.Reading
    }

    func access(_ feature: VolumeVCP, delta: Int? = nil, expected: Sample? = nil,
                restore: Int? = nil, connected: () -> Bool = { true }) throws -> Sample {
        guard connected(), Self.current(id) == self else { throw VolumeError.changed }
        let buses = VolumeBus.buses(self)
        guard !buses.isEmpty else { throw VolumeError.unavailable }
        func read(_ bus: VolumeBus) -> [UInt8]? {
            guard connected(), Self.current(id) == self else { return nil }
            return bus.exchange(feature)
        }
        let matches = buses.compactMap { bus in read(bus).map { (bus, $0) } }
        guard matches.count == 1, let (bus, reply) = matches.first else { throw VolumeError.unsupported }
        func stable() -> Bool {
            connected() && Self.current(id) == self && VolumeBus.buses(self).map(\.id).sorted() == buses.map(\.id).sorted()
        }
        guard stable() else { throw VolumeError.changed }
        if feature == .mute && feature.unsupported(reply) { throw VolumeError.noMute(bus.id) }
        guard let reading = feature.parse(reply) else { throw VolumeError.unsupported }
        let sample = Sample(endpoint: bus.id, reading: reading)
        guard expected == nil || sample == expected else { throw VolumeError.changed }
        guard let target = restore ?? delta.map({ feature.target(reading, delta: $0) }) else { return sample }
        guard (0...reading.maximum).contains(target),
              feature != .mute || target == 1 || target == 2 else { throw VolumeError.changed }
        let result = try feature.change(reading, to: target, stable: stable, read: { read(bus).flatMap(feature.parse) },
                                       write: { bus.exchange(feature, value: $0) != nil })
        return Sample(endpoint: bus.id, reading: result)
    }
}

struct VolumeState: Sendable {
    var volume: VolumeVCP.Reading?
    var muted: Bool?
    var viaVolume = false
    var canRestore = false
}

// The saved raw value belongs to this display, EDID, bus and range only.
struct VolumeMemory {
    private struct Saved {
        let display: VolumeDisplay
        let sample: VolumeDisplay.Sample
    }
    private var saved: [UInt32: Saved] = [:]

    mutating func target(_ display: VolumeDisplay, _ current: VolumeDisplay.Sample,
                         toggle: Bool) throws -> Int? {
        let previous = saved[display.id]
        guard current.reading.value == 0 else {
            saved[display.id] = nil
            return toggle ? 0 : nil
        }
        guard let previous, previous.display == display, previous.sample.endpoint == current.endpoint,
              previous.sample.reading.maximum == current.reading.maximum else {
            saved[display.id] = nil
            if toggle { throw VolumeError.noSavedVolume }
            return nil
        }
        return previous.sample.reading.value
    }

    mutating func verified(_ display: VolumeDisplay, before: VolumeDisplay.Sample,
                           after: VolumeDisplay.Sample) {
        guard before.endpoint == after.endpoint, before.reading.maximum == after.reading.maximum,
              before.reading.value > 0, after.reading.value == 0 else {
            saved[display.id] = nil
            return
        }
        saved[display.id] = Saved(display: display, sample: before)
    }

    // A saved level is valid only while we can still verify fallback mute.
    mutating func access(_ display: VolumeDisplay, delta: Int?,
                         transfer: (VolumeVCP, Int?, VolumeDisplay.Sample?, Int?) throws -> VolumeDisplay.Sample) throws -> VolumeState {
        var state = VolumeState()
        defer { if !state.canRestore { saved[display.id] = nil } }
        let toggle = delta == 0
        var volume: VolumeDisplay.Sample?
        if let delta, !toggle {
            // A manual step can return an externally raised level to zero.
            saved[display.id] = nil
            volume = try transfer(.volume, delta, nil, nil)
        } else if !toggle {
            volume = try? transfer(.volume, nil, nil, nil)
        }
        state.volume = volume?.reading
        do {
            let mute = try transfer(.mute, toggle ? 0 : nil, nil, nil)
            state.muted = mute.reading.value == 1
            // Some displays change the volume register when toggling hardware mute.
            if toggle { state.volume = try? transfer(.volume, nil, nil, nil).reading }
        } catch VolumeError.noMute(let endpoint) {
            if toggle { volume = try transfer(.volume, nil, nil, nil) }
            guard let volume, volume.endpoint == endpoint else { throw VolumeError.unsupported }
            state.viaVolume = true
            if toggle {
                guard let level = try target(display, volume, toggle: volume.reading.value != 0) else {
                    state.volume = volume.reading
                    state.muted = true
                    return state
                }
                let verified = try transfer(.volume, nil, volume, level)
                self.verified(display, before: volume, after: verified)
                state.volume = verified.reading
                state.muted = verified.reading.value == 0
                state.canRestore = state.muted == true
            } else {
                state.muted = volume.reading.value == 0
                state.canRestore = try target(display, volume, toggle: false) != nil
            }
        } catch {
            if toggle || volume == nil || error as? VolumeError == .changed { throw error }
        }
        return state
    }
}

final class VolumeSession: @unchecked Sendable {
    private let lock = NSLock()
    private var memory = VolumeMemory()

    func access(_ display: VolumeDisplay, delta: Int? = nil,
                connected: () -> Bool = { true }) throws -> VolumeState {
        try lock.withLock {
            try memory.access(display, delta: delta) { feature, step, expected, level in
                try display.access(feature, delta: step, expected: expected, restore: level, connected: connected)
            }
        }
    }
}

#if !XE_VOLUME_PROBE
import SwiftUI

@MainActor final class DisplayVolume: ObservableObject {
    static let shared = DisplayVolume()
    private var session = VolumeSession()
    private var connection = Brightness.PendingTransfer()
    @Published private(set) var revision = 0
    @Published private(set) var states: [CGDirectDisplayID: VolumeState] = [:]
    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(invalidate),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(invalidate),
                name: name, object: nil)
        }
    }

    @objc private func invalidate() {
        connection.cancel()
        connection = Brightness.PendingTransfer()
        session = VolumeSession()
        states.removeAll()
        revision &+= 1
    }

    private func message(_ error: Error, feature: VolumeVCP, lang: Lang) -> String {
        switch error as? VolumeError {
        case .changed:
            return lang.t("显示器连接或读数已变化，请重新检测。", "Display connection or reading changed. Rescan the display.")
        case .unconfirmed:
            return lang.t("写入后无法确认，请检查显示器菜单。", "Could not verify the change. Check the monitor menu.")
        case .noSavedVolume:
            return lang.t("音量已为零，未保存原音量。请手动调高音量。", "Volume is zero. Raise it manually to set a level.")
        case .unsupported, .noMute:
            return feature == .mute ? lang.t("此屏未提供可验证的 DDC/CI 静音控制。", "No verifiable DDC/CI mute control.")
                : lang.t("此屏未提供可验证的 DDC/CI 音量控制。", "No verifiable DDC/CI volume control.")
        default:
            return lang.t("无法唯一识别外接屏的 DDC/CI 端口。", "No unique external display DDC/CI port.")
        }
    }

    func refresh(displayID: CGDirectDisplayID, delta: Int? = nil, lang: Lang) async -> String? {
        guard let display = VolumeDisplay.current(displayID) else {
            if states[displayID] != nil { invalidate() }
            return message(VolumeError.unavailable, feature: .volume, lang: lang)
        }
        let pending = Brightness.PendingTransfer()
        let session = session, connection = connection
        let result: Result<VolumeState, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Brightness.io.async {
                    guard pending.wanted() else { continuation.resume(returning: .failure(VolumeError.changed)); return }
                    continuation.resume(returning: Result { try session.access(display, delta: delta, connected: connection.wanted) })
                }
            }
        } onCancel: { pending.cancel() }
        guard connection.wanted(), VolumeDisplay.current(displayID) == display else {
            if connection.wanted() { invalidate() }
            return message(VolumeError.changed, feature: .volume, lang: lang)
        }
        switch result {
        case .success(let state):
            states[displayID] = state
            if delta == 0, state.viaVolume, state.muted == true, !state.canRestore {
                return message(VolumeError.noSavedVolume, feature: .mute, lang: lang)
            }
            return nil
        case .failure(let error):
            states[displayID] = nil
            return message(error, feature: delta == 0 ? .mute : .volume, lang: lang)
        }
    }

    func adjust(displayID: CGDirectDisplayID, delta: Int, lang: Lang) async -> String? {
        await refresh(displayID: displayID, delta: delta, lang: lang)
    }
}

@MainActor struct DisplayVolumeControls: View {
    let displayID: CGDirectDisplayID
    let lang: Lang
    @ObservedObject private var controller = DisplayVolume.shared
    private var state: VolumeState { controller.states[displayID] ?? VolumeState() }
    private var volume: VolumeVCP.Reading? { state.volume }
    @State private var error: String?
    @State private var busy = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { change(-5) } label: { Image(systemName: "speaker.minus") }
                    .help(lang.t("降低外屏音量", "Lower display volume"))
                    .disabled(volume == nil || busy)
                Text(volume.map { "\($0.percent)%" } ?? "—").monospacedDigit()
                Button { change(5) } label: { Image(systemName: "speaker.plus") }
                    .help(lang.t("提高外屏音量", "Raise display volume"))
                    .disabled(volume == nil || busy)
                Button { change(0) } label: {
                    Image(systemName: state.muted == true ? "speaker.slash.fill" : "speaker.wave.2")
                }
                .help(state.muted == true ? lang.t("取消静音", "Unmute") : lang.t("静音", "Mute"))
                .disabled(state.muted == nil || busy)
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help(lang.t("重新检测音量和静音", "Refresh volume and mute"))
                    .disabled(busy)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            } else if state.viaVolume {
                Text(state.muted == true && !state.canRestore
                     ? lang.t("音量已为零，请手动调高。", "Volume is zero. Raise it manually.")
                     : lang.t("静音时音量归零，取消静音时恢复原音量。", "Mute sets volume to zero. Unmute restores the previous level."))
                    .font(.caption).foregroundStyle(.secondary)
            } else if !busy && (volume == nil || state.muted == nil) {
                Text(volume == nil ? lang.t("此屏不支持 DDC/CI 音量调节", "DDC/CI volume unavailable")
                     : lang.t("此屏不支持 DDC/CI 静音", "DDC/CI mute unavailable"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: [UInt64(displayID), UInt64(controller.revision)]) {
            if controller.revision != 0 {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            await refresh()
        }
    }

    private func change(_ delta: Int) {
        busy = true
        Task {
            error = await controller.adjust(displayID: displayID, delta: delta, lang: lang)
            busy = false
        }
    }

    private func refresh() async {
        busy = true
        let failure = await controller.refresh(displayID: displayID, lang: lang)
        guard !Task.isCancelled else { return }
        error = failure
        busy = false
    }
}
#endif
