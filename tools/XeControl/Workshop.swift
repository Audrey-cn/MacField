import Foundation
import Metal
import IOKit

// Match the Gen12 auto-budget in whateverxe-z690-beyond-mac.patch.
func workingSetMB(_ gb: Int) -> Int {
    let rounded = min(65024, max(3584, gb * 1024 * 36 / 100 / 256 * 256))
    return rounded.isMultiple(of: 4096) ? rounded - 512 : rounded
}

func plan(_ gb: Int) -> String {
    let working = workingSetMB(gb)
    return "Gen12 • \(gb) GB RAM\nWired \(gb * 512) MB\nWorkingSet \(working) MB\n" +
        String(format: "Low32 0x%08X", UInt32(truncatingIfNeeded: working << 20))
}

enum AuditError: String, LocalizedError {
    case invalid = "Expected OpenCore Kernel/Add, Kernel/Quirks and NVRAM/Add."
    case changed = "The file changed during inspection. Run the audit again."
    case unsafe = "Apply requires a regular, unlinked file."
    var errorDescription: String? { rawValue }
}

func audit(_ url: URL, apply: Bool = false, targetHybrid: Bool? = nil) throws -> String {
    typealias Map = [String: Any]
    let bytes = try Data(contentsOf: url)
    var format = PropertyListSerialization.PropertyListFormat.xml
    guard var root = try PropertyListSerialization.propertyList(from: bytes, format: &format) as? Map,
          var kernel = root["Kernel"] as? Map, let entries = kernel["Add"] as? [Map],
          var quirks = kernel["Quirks"] as? Map,
          let nvram = root["NVRAM"] as? Map, let add = nvram["Add"] as? Map else {
        throw AuditError.invalid
    }
    let apple = add.first { $0.key.uppercased() == "7C436110-AB2A-4BBB-A880-FE41995C9F82" }?.value as? Map
    let args = arguments(apple?["boot-args"] as? String ?? "")
    let names = entries.filter { $0["Enabled"] as? Bool == true }.compactMap {
        ($0["BundlePath"] as? String).map { ($0 as NSString).lastPathComponent.lowercased() }
    }
    let xe = names.contains("whateverxe.kext")
    let green = names.contains("whatevergreen.kext")
    var report = [String]()
    if xe && green {
        report.append("Fix • Both graphics plugins enabled. Select one for the target GPU.")
    } else {
        report.append(xe ? "Pass • WhateverXe enabled alone" : "Warn • No WhateverXe. Check the GPU driver before using Xe flags.")
    }
    if xe {
        let lilu = names.firstIndex(of: "lilu.kext")
        let ordered = lilu.map { $0 < (names.firstIndex(of: "whateverxe.kext") ?? 0) } ?? false
        report.append(ordered ? "Pass • Lilu before WhateverXe" : "Fix • Load Lilu before WhateverXe")
        let csr = apple?["csr-active-config"] as? Data
        let mask = csr?.count == 4 ? csr?.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } : nil
        let display = mask.map { String(format: "0x%X", $0) } ?? "unknown"
        report.append("Info • csr-active-config \(display). Verify SIP requirements for the target.")
        for flag in ["-disablegfxfirmware", "-wex-huc-auth", "-wex-vram-auto"] {
            report.append("Info • \(flag) \(args.contains(flag) ? "on" : "off")")
        }
        if !BudgetPlan.valid((apple?["boot-args"] as? String ?? "").split(whereSeparator:{ $0.isWhitespace }).map(String.init)) {
            report.append("Fix • Select one VRAM budget")
        }
        let sched = args.contains("-wex-hfi-sched")
        if sched && (!args.contains("-wex-hfi-enable") || args.contains("-ctrsmt") ||
                     names.contains("cputopologyrebuild.kext") || targetHybrid == false) {
            report.append("Fix • HFI scheduling conflicts with the target, flags or topology plugin")
        } else {
            report.append("Info • -wex-hfi-sched \(sched ? "on" : "off")")
        }
        if targetHybrid == nil { report.append("Info • Target CPU unspecified. Hardware compatibility untested.") }
    }
    if let generic = (root["PlatformInfo"] as? Map)?["Generic"] as? Map {
        let incomplete = ["MLB","SystemSerialNumber","SystemUUID"].contains { key in
            let value = generic[key] as? String ?? ""
            return value.isEmpty || value.hasPrefix("FILL_ME") || value.hasPrefix("CHANGE_ME") || value.hasPrefix("00000000-0000")
        }
        let rom = generic["ROM"] as? Data
        if incomplete || rom?.count != 6 || rom == Data(repeating: 0, count: 6) {
            report.append("Warn • Template identity. Do not install as-is.")
        }
    } else { report.append("Warn • No PlatformInfo/Generic") }
    if quirks["ThirdPartyDrives"] as? Bool == true {
        report.append("Pass • ThirdPartyDrives enabled. Verify SATA TRIM in status.")
    } else if apply {
        guard !report.contains(where: { $0.hasPrefix("Fix") }) else { throw AuditError.invalid }
        guard let value = quirks["ThirdPartyDrives"] as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID(), format != .openStep else { throw AuditError.invalid }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.referenceCount] as? Int == 1 else { throw AuditError.unsafe }
        quirks["ThirdPartyDrives"] = true
        kernel["Quirks"] = quirks
        root["Kernel"] = kernel
        let updated = try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let backup = URL(fileURLWithPath: url.path + ".bak." + stamp)
        try bytes.write(to: backup, options: .withoutOverwriting)
        guard try Data(contentsOf: url) == bytes else { throw AuditError.changed }
        try updated.write(to: url, options: .atomic)
        report.append("Fix • Enabled ThirdPartyDrives. Backup \(backup.path)")
    } else {
        report.append("Fix • ThirdPartyDrives off or missing. Enable for compatible third-party SATA SSDs.")
    }
    return report.joined(separator: "\n")
}

struct BudgetReading: Sendable, Encodable {
    var ram: Int
    var tgl: Bool
    var automatic: Bool
    var fixed: Bool
    var metal, driver: Int?

    var manual:Int? = nil
    var applied:Int? = nil
    var conflict = false
    var target:Int? {
        guard tgl, !conflict, (16...192).contains(ram) else { return nil }
        if let manual { return BudgetPlan.choices(ram).contains(manual) ? manual : nil }
        return workingSetMB(ram)
    }
    var matches:Bool { automatic && !fixed && manual == applied && target != nil && metal == target && driver == target }
    // The default display GPU need not own the Intel driver's shared budget.
    static func workingSet(for ids: [UInt64], devices: [(id: UInt64, bytes: UInt64)]) -> Int? {
        guard ids.count == 1, let id = ids.first, id != 0 else { return nil }
        let matches = devices.filter { $0.id == id }
        guard matches.count == 1, let bytes = matches.first?.bytes, bytes >= 1 << 20 else { return nil }
        return Int(bytes >> 20)
    }

    static func intelWorkingSet() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IntelAccelerator"), &iterator) == KERN_SUCCESS,
              iterator != 0 else { return nil }
        defer { IOObjectRelease(iterator) }
        var ids = [UInt64]()
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { return nil }
            ids.append(id)
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return workingSet(for: ids, devices: MTLCopyAllDevices().map { ($0.registryID, $0.recommendedMaxWorkingSetSize) })
    }

    static func capture() -> Self {
        let flags = XeHost.current.isIntel ? sys("kern.bootargs").split(whereSeparator:{ $0.isWhitespace }).map(String.init) : []
        let tgl = hasTGLDriver()
        return Self(ram:Int(ProcessInfo.processInfo.physicalMemory >> 30),tgl:tgl,
                    automatic:flags.contains("-wex-vram-auto"),fixed:flags.contains("-wex-vram-12g"),
                    metal:tgl ? intelWorkingSet() : MTLCreateSystemDefaultDevice().map {Int($0.recommendedMaxWorkingSetSize >> 20)},
                    driver:driverBudgetMB(),manual:flags.compactMap(BudgetPlan.manual).first,
                    applied:driverBudgetMB("TGLManualVRAMMB"),conflict:!BudgetPlan.valid(flags))
    }

    static func amount(_ mb: Int?) -> String {
        guard let mb else { return "—" }
        return String(format: "%.2f",Double(mb)/1024).replacingOccurrences(of:"0+$",with:"",options:.regularExpression)
            .replacingOccurrences(of:"\\.$",with:"",options:.regularExpression) + " GiB"
    }
    func advice(_ l: Lang) -> String {
        let t=l.t
        if conflict || (automatic && fixed) { return t("两种预算参数同时存在。先在 EFI 副本中排查冲突。","Conflicting budget flags. Review a copy of the EFI first.") }
        if !tgl { return t("显存由系统管理。手动预算仅适用于支持该功能的 Intel Xe 驱动。","macOS manages graphics memory. Manual budgets require a compatible Intel Xe driver.") }
        if metal == nil { return t("无法唯一匹配 Intel 核显的 Metal 工作集。请保留现有预算。","Could not uniquely match the Intel GPU working set. Keep the current budget.") }
        if manual != nil || applied != nil {
            return matches ? t("手动上限与驱动、Metal 读数一致。","Manual limit confirmed by driver and Metal.")
                : t("手动上限尚未验证，请检查候选驱动、启动参数及核显。","Manual limit unverified. Check the candidate, boot arguments and Intel GPU.")
        }
        if target == nil { return t("内存超出本项目的试算范围。建议保留当前设置。","Memory is outside the supported estimate range. Keep current settings.") }
        if matches { return t("自动预算已生效，驱动和 Metal 读数一致。无需调整。","Automatic budget matches both driver and Metal. No change needed.") }
        if fixed { return t("检测到固定档。请勿叠加自动参数。","Fixed budget detected. Do not combine it with automatic mode.") }
        if automatic { return t("自动参数已配置，读数尚未确认。请核对核显与驱动版本。","Automatic flag found. Verify the Intel GPU and driver before changing anything.") }
        return t("尚未启用自动预算。请先确认驱动支持，并备份可启动的 EFI。","Automatic mode is off. Verify driver support and back up a bootable EFI first.")
    }
}

// SYS-13 is an optional ceiling on the existing automatic working set.
// Export only to a fresh, private directory. Never modify a source, NVRAM or ESP.
enum BudgetPlan {
    static let prefix = "wex-vram-mb="
    static let apple = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
    static func choices(_ ram: Int) -> [Int] {
        guard (16...192).contains(ram) else { return [] }
        return stride(from:3584,through:workingSetMB(ram),by:256).filter { !$0.isMultiple(of:4096) }
    }
    static func manual(_ token:String) -> Int? {
        guard token.hasPrefix(prefix), let n=Int(token.dropFirst(prefix.count)),
              token == prefix+String(n), (3584...65024).contains(n), n%256 == 0, n%4096 != 0 else { return nil }
        return n
    }
    static func valid(_ tokens:[String]) -> Bool {
        let requests=tokens.filter { $0.hasPrefix("wex-vram-mb") }
        let auto=tokens.filter { $0 == "-wex-vram-auto" }.count
        let fixed=tokens.filter { $0 == "-wex-vram-12g" }.count
        return auto+fixed<=1 && (requests.isEmpty || (requests.count==1 && auto==1 && manual(requests[0]) != nil))
    }
    enum Failure:String, LocalizedError {
        case range = "Invalid target RAM or working set."
        case driver = "Expected one active Lilu before one WhateverXe, without WhateverGreen."
        case flags = "Invalid or conflicting VRAM boot arguments."
        case output = "Unable to verify private copies."
        var errorDescription:String? { rawValue }
    }
    static func configure(_ data:Data, ram:Int, mb:Int?) throws -> Data {
        typealias Map = [String:Any]
        let values=choices(ram)
        guard !values.isEmpty, mb.map(values.contains) ?? true else { throw Failure.range }
        var fmt = PropertyListSerialization.PropertyListFormat.xml
        guard var root=try PropertyListSerialization.propertyList(from:data,format:&fmt) as? Map,
              let kernel=root["Kernel"] as? Map, let entries=kernel["Add"] as? [Map],
              var nvram=root["NVRAM"] as? Map, var add=nvram["Add"] as? Map,
              add.keys.filter({ $0.uppercased()==apple }).count==1,
              let key=add.keys.first(where:{ $0.uppercased()==apple }),
              var section=add[key] as? Map, let args=section["boot-args"] as? String,
              !args.utf8.contains(0) else { throw AuditError.invalid }
        let names=try entries.compactMap { entry -> String? in
            guard let enabled=entry["Enabled"] as? NSNumber, CFGetTypeID(enabled)==CFBooleanGetTypeID(),
                  let path=entry["BundlePath"] as? String else { throw AuditError.invalid }
            return enabled.boolValue ? (path as NSString).lastPathComponent.lowercased() : nil
        }
        guard names.filter({ ["lilu.kext","whateverxe.kext","whatevergreen.kext"].contains($0) })
                == ["lilu.kext","whateverxe.kext"] else { throw Failure.driver }
        let tokens=args.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard valid(tokens) else { throw Failure.flags }
        var result=tokens.filter { $0 != "-wex-vram-auto" && $0 != "-wex-vram-12g" && !$0.hasPrefix(prefix) }
        result.append("-wex-vram-auto")
        if let mb { result.append(prefix+String(mb)) }
        let text=result.joined(separator:" ")
        guard text.utf8.count<1024 else { throw Failure.flags }
        section["boot-args"]=text
        add[key]=section
        nvram["Add"]=add
        root["NVRAM"]=nvram
        return try PropertyListSerialization.data(fromPropertyList:root,format:fmt,options:0)
    }
    static func export(_ source:URL, ram:Int, mb:Int?) throws -> URL {
        let fm=FileManager.default
        let attr=try fm.attributesOfItem(atPath:source.path)
        guard attr[.type] as? FileAttributeType == .typeRegular,
              let size=attr[.size] as? NSNumber, size.intValue<=4*1024*1024 else { throw AuditError.unsafe }
        let original=try Data(contentsOf:source)
        let next=try configure(original,ram:ram,mb:mb)
        let base=fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/XeControl/Budget")
        guard base.standardizedFileURL.path==base.resolvingSymlinksInPath().path else { throw AuditError.unsafe }
        try fm.createDirectory(at:base,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let dir=base.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            for (name,data) in [("original.plist",original),("config.plist",next)] {
                let file=dir.appendingPathComponent(name)
                try data.write(to:file,options:.withoutOverwriting)
                guard try Data(contentsOf:file)==data else { throw Failure.output }
            }
            guard try Data(contentsOf:source)==original else { throw AuditError.changed }
            return dir
        } catch {
            try? fm.removeItem(at:dir)
            throw error
        }
    }
}
