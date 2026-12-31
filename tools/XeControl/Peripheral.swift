import Foundation
import Darwin
import IOKit
import CoreAudio

// Do not open input devices or collect names, identifiers, addresses or content.
struct PeripheralSnapshot: Codable, Sendable {
    let time: Date
    let usbHID, interfaces: Int?
    let outputAlive: Bool?
    let screens: [ScreenMode]?
    // Optional for snapshots taken before route checks were introduced.
    var outputType: OutputType? = nil
    var bluetoothAvailable: Bool? = nil

    enum OutputType: String, Codable, Sendable {
        case bluetooth, builtIn, other, unknown
        init(_ transport: UInt32?) {
            switch transport {
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case nil, kAudioDeviceTransportTypeUnknown: self = .unknown
            default: self = .other
            }
        }
    }

    private static func inputInterfaces() -> Int? {
        var iter:io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iter) == KERN_SUCCESS else { return nil }
        // Success with no iterator is an empty match, common on SPI-only notebooks.
        guard iter != IO_OBJECT_NULL else { return 0 }
        defer { IOObjectRelease(iter) }
        var count = 0
        while true {
            let service = IOIteratorNext(iter)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            guard let cls = IORegistryEntryCreateCFProperty(service,"bInterfaceClass" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber else { return nil }
            if cls.intValue == 3 { count += 1 }
        }
        return IOIteratorIsValid(iter) != 0 ? count : nil
    }
    private static func network() -> Int? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        var entry: UnsafeMutablePointer<ifaddrs>? = list
        var names = Set<String>()
        while let p = entry {
            let i = p.pointee
            entry = i.ifa_next
            guard let addr = i.ifa_addr, [AF_INET, AF_INET6].contains(Int32(addr.pointee.sa_family)),
                  i.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            let name = String(cString:i.ifa_name)
            if name.hasPrefix("en"), Int(name.dropFirst(2)) != nil { names.insert(name) }
        }
        return names.count
    }
    // Object handles are local to this query. Never read a name, UID or audio samples.
    fileprivate static func readAudio(_ id:AudioObjectID, _ key:AudioObjectPropertySelector) -> [UInt32]? {
        let scope = key == kAudioDevicePropertyStreams ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal
        var address = AudioObjectPropertyAddress(mSelector:key,mScope:scope,mElement:kAudioObjectPropertyElementMain)
        var size:UInt32 = 4
        if key == kAudioHardwarePropertyDevices || key == kAudioDevicePropertyStreams {
            guard AudioObjectGetPropertyDataSize(id,&address,0,nil,&size) == noErr,
                  size <= 16384, size % 4 == 0 else { return nil }
            if size == 0 { return [] }
        }
        var values = [UInt32](repeating:0,count:Int(size)/4)
        let result = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(id,&address,0,nil,&size,$0.baseAddress!) }
        guard result == noErr, Int(size) == values.count*4 else { return nil }
        return values
    }
    static func audio(_ read:(AudioObjectID,AudioObjectPropertySelector)->[UInt32]?) -> (alive:Bool?,type:OutputType?,available:Bool?) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        func selected() -> AudioObjectID? { read(system,kAudioHardwarePropertyDefaultOutputDevice)?.first }
        func transport(_ id:AudioObjectID) -> OutputType { OutputType(read(id,kAudioDevicePropertyTransportType)?.first) }
        func alive(_ id:AudioObjectID) -> Bool? { read(id,kAudioDevicePropertyDeviceIsAlive)?.first.map { $0 != 0 } }
        func bluetoothOutput() -> Bool? {
            guard let devices = read(system,kAudioHardwarePropertyDevices) else { return nil }
            var complete = true
            for id in devices {
                let kind = transport(id)
                if kind == .unknown { complete = false }
                guard kind == .bluetooth else { continue }
                guard let active = alive(id) else { complete = false; continue }
                guard active else { continue }
                guard let streams = read(id,kAudioDevicePropertyStreams) else { complete = false; continue }
                if !streams.isEmpty { return true }
            }
            return complete ? false : nil
        }
        guard let device = selected() else { return (nil,nil,nil) }
        guard device != kAudioObjectUnknown else { return (false,nil,nil) }
        let type = transport(device), online = alive(device)
        let available = type == .bluetooth && online == true ? true : bluetoothOutput()
        guard selected() == device else { return (nil,nil,nil) }
        return (online,type,available)
    }
    static func capture() -> Self {
        let output = audio(readAudio)
        return Self(time:Date(),usbHID:inputInterfaces(),interfaces:network(),outputAlive:output.alive,
                    screens:ScreenMode.capture(),outputType:output.type,bluetoothAvailable:output.available)
    }
    enum Comparison { case missing, same, changed, audioOffline, bluetoothFallback, outputChanged }
    func compare(_ other:Self?) -> Comparison {
        guard let other else { return .missing }
        if outputAlive == false { return .audioOffline }
        if other.outputAlive == true, outputAlive == true, other.outputType == .bluetooth,
           outputType == .builtIn || outputType == .other { return .bluetoothFallback }
        func differs<T:Equatable>(_ a:T?, _ b:T?) -> Bool { if let a, let b { return a != b }; return false }
        if differs(usbHID,other.usbHID) || differs(interfaces,other.interfaces) ||
           differs(outputAlive,other.outputAlive) || differs(screens,other.screens) { return .changed }
        guard usbHID != nil, other.usbHID != nil, interfaces != nil, other.interfaces != nil,
              outputAlive != nil, other.outputAlive != nil, screens != nil, other.screens != nil else { return .missing }
        if outputType == .unknown || other.outputType == .unknown || (outputType == nil) != (other.outputType == nil) { return .missing }
        if outputType != other.outputType { return .outputChanged }
        return .same
    }

    func outputLabel(_ lang:Lang) -> String {
        guard let outputAlive else { return "—" }
        guard outputAlive else { return lang.t("未就绪","Not ready") }
        switch outputType {
        case .bluetooth: return lang.t("蓝牙","Bluetooth")
        case .builtIn: return lang.t("内建","Built-in")
        case .other: return lang.t("其他","Other")
        case .unknown,nil: return lang.t("在线","Online")
        }
    }

    func bluetoothStatus(_ lang:Lang) -> String {
        switch bluetoothAvailable {
        case true: return lang.t("蓝牙输出可用但未选中。","Bluetooth output is available but not selected.")
        case false: return lang.t("未发现蓝牙音频输出。","No Bluetooth audio output found.")
        case nil: return lang.t("蓝牙输出状态未知。","Bluetooth output status is unknown.")
        }
    }

    func bluetoothHint(_ lang:Lang) -> String {
        let action = bluetoothAvailable == false
            ? lang.t("请先重连设备，再到「控制中心 → 声音」确认输出并试播。",
                     " Reconnect the device, check Control Center → Sound, then test playback.")
            : lang.t("请在「控制中心 → 声音」核对蓝牙设备，选回后试播并刷新。",
                     " Check Control Center → Sound, select the Bluetooth device, test playback and refresh.")
        return lang.t("默认输出已从蓝牙切到","Default output changed from Bluetooth to ") + outputLabel(lang)
            + lang.t("。",". ") + bluetoothStatus(lang) + action
    }
}

// HAL metadata only. Stream count is scoped to a direction, while alive and
// transport are global. Never start I/O or export an object handle.
enum MacFieldAudio {
    static func snapshot() -> [String:String] {
        snapshot(read: PeripheralSnapshot.readAudio) { id, scope in
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &bytes) == noErr,
                  Int(bytes).isMultiple(of: MemoryLayout<AudioStreamID>.stride) else { return nil }
            return bytes > 0
        }
    }

    private static func transport(_ value: UInt32?) -> String {
        switch value {
        case kAudioDeviceTransportTypeBuiltIn: "builtIn"
        case kAudioDeviceTransportTypeHDMI: "hdmi"
        case kAudioDeviceTransportTypeDisplayPort: "displayPort"
        case kAudioDeviceTransportTypeUSB: "usb"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeAirPlay: "airPlay"
        case kAudioDeviceTransportTypeVirtual: "virtual"
        case kAudioDeviceTransportTypeAggregate: "aggregate"
        case kAudioDeviceTransportTypePCI: "pci"
        case nil, kAudioDeviceTransportTypeUnknown: "unknown"
        default: "other"
        }
    }

    static func snapshot(read: (AudioObjectID, AudioObjectPropertySelector) -> [UInt32]?,
                         streams: (AudioObjectID, AudioObjectPropertyScope) -> Bool?) -> [String:String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        func selected(_ key: AudioObjectPropertySelector) -> AudioObjectID? { read(system, key)?.first }
        let input = selected(kAudioHardwarePropertyDefaultInputDevice)
        let output = selected(kAudioHardwarePropertyDefaultOutputDevice)
        let devices = read(system, kAudioHardwarePropertyDevices)
        var inputs = [Bool?](), outputs = [Bool?](), live = [Bool?]()
        var inputRoute = "unknown", outputRoute = "unknown", kind = "unknown"
        for id in devices ?? [] {
            let hasInput = streams(id, kAudioObjectPropertyScopeInput)
            let hasOutput = streams(id, kAudioObjectPropertyScopeOutput)
            inputs.append(hasInput)
            outputs.append(hasOutput)
            let alive: Bool?
            if hasOutput != false || id == input || id == output {
                switch read(id, kAudioDevicePropertyDeviceIsAlive)?.first {
                case 1: alive = true
                case 0: alive = false
                default: alive = nil
                }
            } else { alive = nil }
            live.append(hasOutput == false || alive == false ? false : hasOutput == true ? alive : nil)
            func route(_ present: Bool?) -> String {
                if alive == false { return "offline" }
                if present == false { return "noStream" }
                return alive == true && present == true ? "ready" : "unknown"
            }
            if id == input { inputRoute = route(hasInput) }
            if id == output {
                outputRoute = route(hasOutput)
                kind = transport(read(id, kAudioDevicePropertyTransportType)?.first)
            }
        }
        // A route can change while the list is being walked.
        if input != selected(kAudioHardwarePropertyDefaultInputDevice) { inputRoute = "unknown" }
        else if input == kAudioObjectUnknown { inputRoute = "none" }
        if output != selected(kAudioHardwarePropertyDefaultOutputDevice) {
            outputRoute = "unknown"
            kind = "unknown"
        } else if output == kAudioObjectUnknown { outputRoute = "none" }
        func count(_ values: [Bool?]) -> String {
            guard devices != nil, !values.contains(nil) else { return "unknown" }
            return String(values.filter { $0 == true }.count)
        }
        return ["devices": devices.map { String($0.count) } ?? "unknown",
                "inputs": count(inputs), "outputs": count(outputs), "liveOutputs": count(live),
                "defaultInput": inputRoute, "defaultOutput": outputRoute, "outputTransport": kind]
    }
}

#if XE_GUI
import SwiftUI

// USB interface counts miss internal SPI and wireless devices. Query usage
// classes only, without opening devices or reading any input events.
struct InputPresence: Sendable {
    var keyboard = false
    var pointer = false

    static func read() -> Self? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOHIDDevice"),&iterator) == KERN_SUCCESS else { return nil }
        var result = Self()
        guard iterator != IO_OBJECT_NULL else { return result }
        defer { IOObjectRelease(iterator) }
        while true {
            let device = IOIteratorNext(iterator)
            guard device != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(device) }
            func usage(_ key:String) -> Int? {
                (IORegistryEntryCreateCFProperty(device,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber)?.intValue
            }
            switch (usage("PrimaryUsagePage"), usage("PrimaryUsage")) {
            case (1,6): result.keyboard = true
            case (1,2), (13,5): result.pointer = true
            default: break
            }
        }
        return IOIteratorIsValid(iterator) != 0 ? result : nil
    }

    func label(_ l:Lang) -> String {
        switch (keyboard,pointer) {
        case (true,true): l.t("已识别键盘和指针设备","Keyboard and pointer detected")
        case (true,false): l.t("仅识别到键盘","Only a keyboard detected")
        case (false,true): l.t("仅识别到指针设备","Only a pointer detected")
        case (false,false): l.t("未识别到输入设备","No input devices detected")
        }
    }
}

@MainActor final class PeripheralMonitor: ObservableObject {
    @Published private(set) var latest: PeripheralSnapshot?
    @Published private(set) var baseline: PeripheralSnapshot?
    @Published private(set) var early: PeripheralSnapshot?
    @Published private(set) var late: PeripheralSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var armed = false
    private var job:Task<Void,Never>?
    func refresh() {
        guard !busy, !armed else { return }
        busy = true
        job = Task {
            let value = await Task.detached(priority:.utility) { PeripheralSnapshot.capture() }.value
            guard !Task.isCancelled else { return }
            latest = value
            busy = false
        }
    }
    func clear() {
        job?.cancel()
        armed = false
        busy = false
        baseline = nil
        early = nil
        late = nil
        latest = nil
    }
    func sleep() {
        job?.cancel()
        armed = true
        busy = false
        baseline = latest
        early = nil
        late = nil
    }
    func wake() {
        guard armed else { return }
        armed = false
        busy = true
        job = Task {
            let clock = ContinuousClock(), start = clock.now
            for seconds in [2,15] {
                do { try await clock.sleep(until:start.advanced(by:.seconds(seconds))) } catch { return }
                let sample = await Task.detached(priority:.utility) { PeripheralSnapshot.capture() }.value
                guard !Task.isCancelled else { return }
                if seconds == 2 { early = sample } else { late = sample }
                latest = sample
            }
            busy = false
        }
    }
}

struct PeripheralPanel:View {
    let lang:Lang
    @ObservedObject var monitor:PeripheralMonitor
    private func row(_ name:String,_ s:PeripheralSnapshot) -> some View {
        GridRow {
            Text(name)
            Text(s.time,style:.time)
            Text(s.screens.map { String($0.count) } ?? "—")
            Text(s.usbHID.map(String.init) ?? "—")
            Text(s.interfaces.map(String.init) ?? "—")
            Text(s.outputLabel(lang))
        }
    }
    @State private var settings: ContinuitySnapshot?
    @State private var inputs: InputPresence?
    @State private var expanded = false
    @State private var revision = 0
    @State private var checking = false

    private var timers: String {
        guard let settings else { return lang.t("正在读取…","Reading…") }
        return settings.rows(lang).filter { $0.id == "sleep" || $0.id == "display" }
            .map { $0.title + " " + $0.value }.joined(separator:" · ")
    }

    private func comparison(_ s: PeripheralSnapshot) -> String {
        let t = lang.t
        switch s.compare(monitor.baseline) {
        case .same: return t("外设读数与睡前一致","Device readings match the pre-sleep sample")
        case .audioOffline: return t("音频输出未就绪，请检查输出设备。","Audio output is offline. Check the output device.")
        case .bluetoothFallback: return s.bluetoothHint(lang)
        case .outputChanged: return t("默认音频输出类型已变化。","Default audio output type changed.")
        case .changed: return t("外设读数有变化，请核对连接和显示模式。","Readings changed. Check connections and display modes.")
        case .missing: return t("缺少可比读数","Incomplete comparison")
        }
    }

    var body:some View {
        let t = lang.t
        let latest = monitor.latest
        let network = latest?.interfaces.map(String.init) ?? "—"
        let output = latest?.outputLabel(lang) ?? "—"
        Card(title:t("睡眠与外设恢复","Sleep and device recovery"),
             subtitle:t("保持 XeControl 运行，唤醒后会自动检查网络、键盘和音频输出。",
                        "Leave XeControl running to check the network, keyboard and audio after wake."),
             icon:"cable.connector",tint:.teal) {
            ConnectionCheck(lang:lang,index:3,title:t("睡眠计时","Sleep timer"),reading:timers,
                instructions:t("保存工作，从苹果菜单选择「睡眠」。唤醒后确认屏幕亮起，能继续工作。",
                               "Save your work and choose Sleep from the Apple menu. Check the screen and resume working after wake."))
            Divider()
            ConnectionCheck(lang:lang,index:4,title:t("键盘与指针","Keyboard & pointer"),
                reading:inputs?.label(lang) ?? t("输入设备待确认","Check input devices"),
                instructions:t("唤醒后按键并移动鼠标或轻扫触控板，确认首次输入就有响应。",
                               "Try the keyboard and mouse or trackpad as soon as the Mac wakes."))
            Divider()
            ConnectionCheck(lang:lang,index:5,title:t("网络与音频","Network & audio"),
                reading:t("活跃接口 ","Active interfaces ") + network + t(" · 默认输出 "," · Default output ") + output,
                instructions:t("打开网页并播放声音，确认仍从原来的设备输出。",
                               "Load a webpage and play audio through the original device."))
            Divider()
            if monitor.early != nil, let latest {
                Text(comparison(latest)).font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button { expanded.toggle() } label: {
                    Label(t("外设采样详情","Device samples"),systemImage:expanded ? "minus.circle" : "plus.circle")
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                if monitor.armed {
                    Text(t("等待唤醒","Waiting for wake")).foregroundStyle(.secondary)
                } else if checking || monitor.busy {
                    ProgressView().controlSize(.small)
                    Text(t("正在读取…","Reading…")).foregroundStyle(.secondary)
                } else if let latest {
                    let incomplete = latest.screens == nil || latest.usbHID == nil || latest.interfaces == nil || latest.outputAlive == nil
                    RefreshReadback(date:latest.time,
                        result:incomplete ? t("部分读数缺失","Incomplete readings") : t("外设读数","Device readings"),
                        warning:incomplete)
                }
                Link(t("锁定屏幕设置","Lock Screen Settings"),destination:URL(string:"x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")!)
                Button(t("刷新外设","Refresh devices")) {
                    monitor.refresh()
                    checking = true
                    revision += 1
                }.disabled(checking || monitor.busy || monitor.armed)
            }.controlSize(.small)
            if expanded {
                Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:8) {
                    GridRow {
                        Text(t("记录","Reading"))
                        Text(t("时间","Time"))
                        Text(t("显示器","Displays"))
                        Text("USB HID")
                        Text(t("网络接口","Network"))
                        Text(t("音频输出","Output"))
                    }.font(.caption).foregroundStyle(.secondary)
                    if let before = monitor.baseline { row(t("睡前最近","Last before sleep"),before) }
                    if let first = monitor.early { row(t("唤醒初期","Early wake"),first) }
                    if let last = monitor.late { row(t("再次检查","Follow-up"),last) }
                    if let latest, latest.time != monitor.late?.time, latest.time != monitor.early?.time {
                        row(t("最新","Latest"),latest)
                    }
                }.monospacedDigit().padding(.vertical,8)
                if let latest, latest.outputAlive == true, latest.outputType == .builtIn || latest.outputType == .other,
                   latest.compare(monitor.baseline) != .bluetoothFallback {
                    Text(latest.bluetoothStatus(lang)).font(.caption).foregroundStyle(.secondary)
                }
                Text(t("网络只统计已启用且有地址的 en 接口。","Network counts active en interfaces with an address."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.onAppear { if monitor.latest == nil { monitor.refresh() } }
        .task(id:monitor.latest?.time) {
            let read = await Task.detached(priority:.utility) { InputPresence.read() }.value
            if !Task.isCancelled { inputs=read }
        }
        .task(id:revision) {
            checking = true
            let result = await Task.detached { ContinuitySnapshot.capture() }.value
            guard !Task.isCancelled else { return }
            settings = result
            checking = false
        }
    }
}
#endif
