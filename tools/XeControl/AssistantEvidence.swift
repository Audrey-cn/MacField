import Foundation
import IOKit
import Metal

struct AssistantEvidence: Sendable {
    let hardware: [String]
    let diagnostics: String

    static func capture(_ language: Lang = .systemDefault) -> Self? {
        guard XeHost.current.isIntel else { return nil }
        let t = language.t
        let process = ProcessInfo.processInfo
        let ram = Double(process.physicalMemory) / 1_073_741_824
        var hardware = [
            "CPU: \(sys("machdep.cpu.brand_string"))",
            "RAM: \(String(format: "%.2f", ram)) GiB",
            "macOS: \(sys("kern.osproductversion")) (\(sys("kern.osversion")))",
            t("物理主板 / BIOS：未核实", "Physical board / BIOS: unverified")
        ]
        let devices = MTLCopyAllDevices()
        let identities = devices.map { pci($0.registryID) }
        let profiles = devices.isEmpty ? [] : displays()
        let ids = identities.compactMap { $0?.entry }
        if devices.isEmpty { hardware.append(t("Metal GPU：未发现设备", "Metal GPU: no devices found")) }
        for (device, identity) in zip(devices, identities) {
            let unique = identities.filter { $0?.id == identity?.id }.count == 1
            hardware.append(gpuRow(language, name: device.name, unified: device.hasUnifiedMemory,
                                   identity: identity, profiles: unique ? profiles : []))
        }
        hardware += pciDevices(language, excluding: Set(ids))

        // Use the checkup's targeted probes. The full scan also reads boot arguments
        // and runs system_profiler for disks, neither of which is needed here.
        var notes = ["XeControl \(XeRelease.version) · \(Date().ISO8601Format())"]
        for device in devices {
            let metal3 = device.supportsFamily(.metal3) ? t("支持", "supported") : t("未报告支持", "not reported")
            notes.append("\(safeName(device.name) ?? "Metal GPU") · Metal 3: \(metal3)")
        }
        let memory = GraphicsMemory.read()
        notes.append(memory.pressure.message(language))
        notes.append(t("热状态", "Thermal state") + ": " + String(describing: process.thermalState))
        if hasTGLDriver() {
            let firmware = SiliconSnapshot.firmwareReady().map {
                $0 ? t("就绪", "ready") : t("未就绪", "not ready")
            } ?? t("探针不完整", "incomplete probe")
            notes.append("AppleIntelTGLGraphics · GuC / HuC: \(firmware)")
        }
        let history = GPUHistory.read()
        let hold = history?.hold ?? GPUHistory.hasHold()
        notes.append("media.hold: " + (hold ? t("保护生效", "active") : t("未发现", "absent")))
        if let history {
            notes.append(history.recentSummary(language))
        } else {
            notes.append(t("GPU 重启报告时间无法核实", "GPU restart report timestamps unavailable"))
        }
        return Self(hardware: hardware, diagnostics: notes.joined(separator: "\n"))
    }

    private struct PCI {
        let entry: UInt64
        let vendor, device: UInt32
        let revision: UInt32?

        var id: String { String(format: "%04x:%04x", vendor, device) }
    }

    private static func number(_ entry: io_registry_entry_t, _ key: String) -> UInt32? {
        let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        if let data = value as? Data, data.count == 4 {
            return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        }
        return (value as? NSNumber).flatMap { UInt32(exactly: $0.int64Value) }
    }

    private static func pci(_ registryID: UInt64) -> PCI? {
        var node = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
        guard node != 0 else { return nil }
        defer { IOObjectRelease(node) }
        while IOObjectConformsTo(node, "IOPCIDevice") == 0 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(node)
            node = parent
        }
        guard let vendor = number(node, "vendor-id"), let device = number(node, "device-id"),
              vendor > 0, vendor < 0xffff, device < 0xffff else { return nil }
        let revision = number(node, "revision-id").flatMap { $0 <= 0xff ? $0 : nil }
        var entry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(node, &entry) == KERN_SUCCESS else { return nil }
        return PCI(entry: entry, vendor: vendor, device: device, revision: revision)
    }

    private static func safeName(_ value: String?) -> String? {
        guard let value, value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9 .()+®™_-]{0,95}\z"#,
                                     options: .regularExpression) != nil else { return nil }
        return value
    }

    private struct Display: Decodable {
        let model, vendor, device, revision, shared, dedicated: String?
        enum CodingKeys: String, CodingKey {
            case model = "sppci_model", vendor = "spdisplays_vendor"
            case device = "spdisplays_device-id", revision = "spdisplays_revision-id"
            case shared = "spdisplays_vram_shared", dedicated = "spdisplays_vram"
        }
    }

    private struct Profile: Decodable {
        let SPDisplaysDataType: [Display]
    }

    private static func displays() -> [Display] {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPDisplaysDataType", "-json", "-timeout", "8"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return [] }
        return (try? JSONDecoder().decode(Profile.self, from: data))?.SPDisplaysDataType ?? []
    }

    private static func hex(_ value: String?) -> UInt32? {
        guard let value, value.hasPrefix("0x") else { return nil }
        return UInt32(value.dropFirst(2), radix: 16)
    }

    private static func matches(_ profile: Display, _ id: PCI) -> Bool {
        let vendor: UInt32?
        switch profile.vendor {
        case "Intel", "sppci_vendor_intel": vendor = 0x8086
        case "AMD", "sppci_vendor_amd": vendor = 0x1002
        case "NVIDIA", "sppci_vendor_nvidia": vendor = 0x10de
        default: vendor = hex(profile.vendor)
        }
        guard vendor == id.vendor, hex(profile.device) == id.device else { return false }
        if let revision = id.revision, profile.revision != nil {
            return hex(profile.revision) == revision
        }
        return true
    }

    private static func gpuRow(_ language: Lang, name: String, unified: Bool, identity: PCI?,
                               profiles: [Display]) -> String {
        let t = language.t
        let name = safeName(name) ?? t("未知", "unknown")
        let memory = unified ? t("共享内存", "shared memory") : t("独立内存", "dedicated memory")
        let fallback = "Metal GPU: " + name + " · " + memory
        guard let id = identity else { return fallback }
        let candidates = profiles.filter { matches($0, id) }
        let profile = candidates.count == 1 ? candidates.first : nil
        var pciSummary = " · PCI " + id.id
        if let revision = id.revision ?? hex(profile?.revision), revision <= 0xff {
            pciSummary += String(format: " rev %02x", revision)
        }
        guard let profile else { return fallback + pciSummary }
        var row = "Metal GPU: " + name
        if let model = safeName(profile.model) {
            row = "GPU: " + model + (model == name ? "" : " · Metal: " + name)
        }
        row += pciSummary
        let capacity = profile.shared ?? profile.dedicated
        if let capacity, capacity.range(of: #"\A[1-9][0-9]{0,7} (MB|GB)\z"#, options: .regularExpression) != nil {
            let kind = profile.shared == nil ? t("独立显存", "dedicated VRAM") : t("共享显存", "shared VRAM")
            row += " · " + kind + ": " + capacity
        } else {
            row += " · " + memory
        }
        return row
    }

    private static func pciDevices(_ language: Lang, excluding reported: Set<UInt64>) -> [String] {
        let t = language.t
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"),
                                           &iterator) == KERN_SUCCESS else {
            return [t("PCI 设备：读取失败", "PCI devices: unavailable")]
        }
        defer { IOObjectRelease(iterator) }
        var rows = [String]()
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let code = number(entry, "class-code"), let vendor = number(entry, "vendor-id"),
                  let device = number(entry, "device-id"), vendor < 0xffff, vendor != 0, device < 0xffff else { continue }
            let kind: String
            switch (code >> 16) & 0xff {
            case 0x03:
                var id: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS, reported.contains(id) { continue }
                kind = t("显卡", "GPU")
            case 0x02: kind = t("网络", "Network")
            default: continue
            }
            var row = "PCI \(kind): " + String(format: "%04X:%04X", vendor, device)
            if code >> 16 == 3, let mb = number(entry, "VRAM,totalMB"), mb > 0 {
                row += " · VRAM,totalMB: \(mb)"
            }
            rows.append(row)
        }
        if rows.isEmpty { return [t("PCI 设备：未取得有效 ID", "PCI devices: no valid IDs")] }
        return rows.sorted()
    }
}
