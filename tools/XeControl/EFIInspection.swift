import Foundation
import CryptoKit

// Keep paths, identity values and raw configuration out of the result returned to the UI.
struct EFIInspection: Sendable {
    enum Level: Int, Sendable {
        case stop, review, ok, note
        func title(_ l: Lang) -> String {
            switch self {
            case .stop: l.t("需修复", "Fix")
            case .review: l.t("待核实", "Review")
            case .ok: l.t("已核对", "Checked")
            case .note: l.t("说明", "Info")
            }
        }
    }
    struct Finding: Sendable {
        let level: Level
        let title, detail: String

        init(_ level: Level, _ title: String, _ detail: String) {
            self.level = level
            self.title = title
            self.detail = detail
        }
    }

    let scope: String
    let target: String
    var kexts = 0, tables = 0, drivers = 0
    var checks = [Finding]()
    var comparison = [Finding]()
    var selectedDrivers = Set<String>()

    mutating func compareRuntime(_ loaded: [String]?, lang l: Lang) {
        let title = l.t("本机驱动对照", "Local driver comparison")
        guard let loaded else {
            checks.append(Finding(.review, title, l.t("无法读取本机加载清单，未比较。", "Local loaded drivers unavailable.")))
            return
        }
        let runtime = Set(loaded)
        let onlyCopy = selectedDrivers.subtracting(runtime).sorted().joined(separator: ", ")
        let onlyLocal = runtime.subtracting(selectedDrivers).sorted().joined(separator: ", ")
        var detail = [String]()
        if !onlyCopy.isEmpty { detail.append(l.t("仅副本选中 ", "Selected in copy only ") + onlyCopy) }
        if !onlyLocal.isEmpty { detail.append(l.t("仅本机已加载 ", "Loaded locally only ") + onlyLocal) }
        if detail.isEmpty {
            detail.append(selectedDrivers.isEmpty ? l.t("无可比驱动。", "No comparable drivers.") :
                           l.t("已识别的驱动名称一致。", "Recognized driver names agree."))
        }
        detail.append(l.t("副本可能属于其他电脑，不能确认启动来源。", "A copy may belong to another Mac. Boot source unverified."))
        checks.append(Finding(onlyCopy.isEmpty && onlyLocal.isEmpty ? .note : .review, title,
                              detail.joined(separator: " · ")))
        checks.sort { $0.level.rawValue < $1.level.rawValue }
    }
    var issues: Int { checks.filter { $0.level == .stop }.count }
    var pending: Int { checks.filter { $0.level == .review }.count }
    func summary(_ l: Lang) -> String {
        var lines = ["XeControl · \(scope) · Darwin \(target)",
                     "Kext \(kexts) · ACPI \(tables) · UEFI \(drivers)"]
        for row in checks { lines.append("[\(row.level.title(l))] \(row.title) · \(row.detail)") }
        if !comparison.isEmpty {
            lines.append(l.t("配置差异（对照 → 检查对象）", "Configuration differences (reference → inspected)"))
            for row in comparison { lines.append("[\(row.level.title(l))] \(row.title) · \(row.detail)") }
        }
        lines.append(l.t("仅离线检查，未验证实机启动或恢复。", "Offline only. Boot and restore have not been tested."))
        return lines.joined(separator: "\n")
    }
}

enum EFIInspector {
    private typealias Map = [String: Any]
    private typealias Line = EFIInspection.Finding
    private static let apple = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
    private enum Failure: Error { case invalid }

    private static func require(_ condition: Bool) throws {
        if !condition { throw Failure.invalid }
    }

    // Refuse symlink hops, device files, malformed relative paths and empty payloads.
    private static func attributes(_ url: URL, folder: Bool = false) throws -> [FileAttributeKey: Any] {
        try require(url.isFileURL && url.standardizedFileURL.path == url.resolvingSymlinksInPath().path)
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        try require(info[.type] as? FileAttributeType == (folder ? .typeDirectory : .typeRegular))
        if !folder { try require((info[.size] as? NSNumber)?.intValue ?? 0 > 0) }
        return info
    }

    private static func bytes(_ url: URL) throws -> Data {
        let info = try attributes(url)
        try require((info[.size] as? NSNumber)?.intValue ?? Int.max <= 8 * 1024 * 1024)
        return try Data(contentsOf: url)
    }

    private static func plist(_ file: URL) throws -> Map {
        guard let root = try PropertyListSerialization.propertyList(from: bytes(file), format: nil) as? Map else {
            throw Failure.invalid
        }
        return root
    }

    private static func relative(_ value: Any?) throws -> String {
        guard let value = value as? String else { throw Failure.invalid }
        let path = value.replacingOccurrences(of: "\\", with: "/")
        let components = path.components(separatedBy: "/")
        try require(!path.contains(":") && !path.contains("\0") && components.allSatisfy {
            !$0.isEmpty && $0 != ".." && $0 != "." && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        return path
    }

    private struct Input {
        let root: Map
        let oc, efi, backup: URL?
        var generic: Map? { (root["PlatformInfo"] as? Map)?["Generic"] as? Map }
        var options: Map? {
            ((root["NVRAM"] as? Map)?["Add"] as? Map)?.first { $0.key.uppercased() == apple }?.value as? Map
        }
        var flags: Set<String> {
            Set((options?["boot-args"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
        }

        init(_ url: URL) throws {
            let fm = FileManager.default
            var directory: ObjCBool = false
            try require(url.isFileURL && fm.fileExists(atPath: url.path, isDirectory: &directory))
            if directory.boolValue {
                _ = try attributes(url, folder: true)
                let containsManifest = fm.fileExists(atPath: url.appendingPathComponent("manifest.json").path)
                if containsManifest || fm.fileExists(atPath: url.appendingPathComponent("EFI/OC").path) {
                    backup = containsManifest ? url : nil
                    efi = url.appendingPathComponent("EFI")
                    oc = url.appendingPathComponent("EFI/OC")
                } else if fm.fileExists(atPath: url.appendingPathComponent("OC").path) {
                    backup = nil
                    efi = url
                    oc = url.appendingPathComponent("OC")
                } else {
                    backup = nil
                    efi = nil
                    oc = url
                }
                guard let oc else { throw Failure.invalid }
                root = try plist(oc.appendingPathComponent("config.plist"))
            } else {
                oc = nil
                efi = nil
                backup = nil
                root = try plist(url)
            }
            try require((root["Kernel"] as? Map)?["Add"] is [Map] && root["NVRAM"] is Map)
        }

        func entries(_ section: String) throws -> [(Int, Map)] {
            guard let list = (root[section] as? Map)?[section == "UEFI" ? "Drivers" : "Add"] as? [Map],
                  list.count <= 2048 else { throw Failure.invalid }
            return try list.enumerated().compactMap { index, entry in
                guard let enabled = entry["Enabled"] as? NSNumber,
                      CFGetTypeID(enabled) == CFBooleanGetTypeID() else { throw Failure.invalid }
                return enabled.boolValue ? (index + 1, entry) : nil
            }
        }
    }

    private static func version(_ value: String) throws -> Int {
        let parts = value.components(separatedBy: ".")
        try require(value.utf8.allSatisfy { $0 == 46 || (48...57).contains($0) })
        let numbers = parts.compactMap(Int.init)
        try require(numbers.count == parts.count && (1...3).contains(numbers.count)
                    && numbers.allSatisfy { (0...999).contains($0) })
        let padded = numbers + [0, 0]
        return padded[0] * 1_000_000 + padded[1] * 1000 + padded[2]
    }

    private static func applies(_ entry: Map, _ target: Int) throws -> Bool {
        guard let arch = (entry["Arch"] ?? "Any") as? String,
              ["Any", "x86_64", "i386"].contains(arch),
              let lower = (entry["MinKernel"] ?? "") as? String,
              let upper = (entry["MaxKernel"] ?? "") as? String else { throw Failure.invalid }
        let min = lower.isEmpty ? 0 : try version(lower)
        let max = upper.isEmpty ? Int.max : try version(upper)
        try require(min <= max)
        return arch != "i386" && (min...max).contains(target)
    }

    private static func checkKext(_ entry: Map, _ oc: URL?, _ path: String) throws {
        let metadata = try relative(entry["PlistPath"])
        guard (metadata as NSString).lastPathComponent == "Info.plist", let raw = entry["ExecutablePath"] as? String else {
            throw Failure.invalid
        }
        let binary = raw.isEmpty ? "" : try relative(raw)
        guard let oc else { return }
        let base = oc.appendingPathComponent("Kexts").appendingPathComponent(path)
        let info = try plist(base.appendingPathComponent(metadata))
        try require((info["CFBundleExecutable"] as? String ?? "") == (binary as NSString).lastPathComponent)
        if !binary.isEmpty { _ = try attributes(base.appendingPathComponent(binary)) }
    }

    private static func known(_ path: String) -> String? {
        // Only emit constants. Even a user-supplied filename may contain personal data.
        ["Lilu.kext", "WhateverXe.kext", "WhateverGreen.kext", "AppleALC.kext", "VirtualSMC.kext",
         "CpuTopologyRebuild.kext", "OpenRuntime.efi", "OpenCanopy.efi",
         "SSDT-XHCI-S3D.aml", "SSDT-WAKE-FIX.aml"].first { $0.lowercased() == path.lowercased() }
    }

    private static func checkFiles(_ input: Input, _ target: Int, _ l: Lang, _ report: inout EFIInspection) throws {
        let t = l.t
        if let oc = input.oc {
            var missing = [String]()
            if (try? attributes(oc.appendingPathComponent("OpenCore.efi"))) == nil { missing.append("OpenCore.efi") }
            if let efi = input.efi, (try? attributes(efi.appendingPathComponent("BOOT/BOOTx64.efi"))) == nil {
                missing.append("BOOTx64.efi")
            }
            if !missing.isEmpty {
                report.checks.append(Line(.stop, t("引导文件", "Boot files"),
                    t("缺少、空文件或不可读", "Missing, empty or unreadable") + " · " + missing.joined(separator: ", ")))
            } else if input.efi == nil {
                report.checks.append(Line(.review, "BOOTx64.efi", t("仅选中了 OC。请选择上一级 EFI 检查启动文件。", "Select the parent EFI to check the boot file.")))
            } else {
                report.checks.append(Line(.ok, t("引导文件", "Boot files"), "BOOTx64.efi · OpenCore.efi"))
            }
        } else {
            report.checks.append(Line(.review, t("文件依赖", "Dependencies"), t("仅检查了配置。选择 EFI 目录可核对实际文件。", "Configuration only. Select an EFI folder to inspect the files.")))
        }

        var activeNames = [String]()
        var runtime = false
        for section in ["Kernel", "ACPI", "UEFI"] {
            let kernel = section == "Kernel"
            let group = section == "UEFI" ? "UEFI/Drivers" : section + "/Add"
            guard let entries = try? input.entries(section) else {
                report.checks.append(Line(.stop, group, t("列表缺失或启用状态无效。", "Missing list or invalid enablement.")))
                continue
            }
            var failures = [String]()
            var count = 0
            for (index, item) in entries {
                try Task.checkCancellation()
                var identifier = "#\(index)"
                do {
                    let path = try relative(item[kernel ? "BundlePath" : "Path"])
                    let name = (path as NSString).lastPathComponent.lowercased()
                    if let module = known(name) { identifier += " " + module }
                    if kernel {
                        guard try applies(item, target) else { continue }
                        activeNames.append(name)
                    }
                    count += 1
                    if kernel {
                        try require(name.hasSuffix(".kext"))
                        try checkKext(item, input.oc, path)
                    } else {
                        let acpi = section == "ACPI"
                        try require(name.hasSuffix(acpi ? ".aml" : ".efi"))
                        if !acpi && name == "openruntime.efi" { runtime = true }
                        if let oc = input.oc {
                            _ = try attributes(oc.appendingPathComponent(acpi ? "ACPI" : "Drivers").appendingPathComponent(path))
                        }
                    }
                } catch {
                    failures.append(identifier)
                }
            }
            if kernel { report.kexts = count } else if section == "ACPI" { report.tables = count } else { report.drivers = count }
            if !failures.isEmpty {
                let ids = failures.prefix(8).joined(separator: ", ") + (failures.count > 8 ? " …" : "")
                report.checks.append(Line(.stop, group, t("有 \(failures.count) 项异常，请按序号核对路径、文件和元数据。", "\(failures.count) invalid entries. Check paths, files and metadata by index.") + " " + ids))
            } else if input.oc != nil {
                report.checks.append(Line(.ok, group, t("已核对 \(count) 项。", "Checked \(count) entries.")))
            }
        }
        if !runtime {
            report.checks.append(Line(.stop, "OpenRuntime.efi", t("未找到已启用的条目。", "No enabled entry found.")))
        }
        let comparable: Set<String> = ["lilu", "virtualsmc", "whateverxe", "whatevergreen", "applealc",
                                       "simplehda", "intelmausi", "intelbtpatcher", "airportitlwm", "itlwm", "forbiddenitlwm"]
        report.selectedDrivers = Set(activeNames.compactMap { name in
            guard name.hasSuffix(".kext") else { return nil }
            let stem = String(name.dropLast(5))
            return stem == "forbiddenitlwm-tahoe" ? "forbiddenitlwm" : comparable.contains(stem) ? stem : nil
        })
        if activeNames.contains("whateverxe.kext") && activeNames.contains("whatevergreen.kext") {
            report.checks.append(Line(.stop, "WhateverXe + WhateverGreen", t("两个图形插件不能同时启用。", "Select only one graphics plugin.")))
        }
        let xe = activeNames.firstIndex(of: "whateverxe.kext")
        let plugins = ["WhateverXe", "WhateverGreen", "AppleALC"]
        let lilu = activeNames.firstIndex(of: "lilu.kext") ?? Int.max
        let enabledPlugins = plugins.filter { activeNames.contains($0.lowercased() + ".kext") }
        let misplaced = enabledPlugins.filter { (activeNames.firstIndex(of: $0.lowercased() + ".kext") ?? Int.max) < lilu }
        if !enabledPlugins.isEmpty {
            let ordered = misplaced.isEmpty
            let names = (ordered ? enabledPlugins : misplaced).joined(separator: ", ")
            report.checks.append(Line(ordered ? .ok : .stop, "Lilu", ordered
                ? t("目标系统的配置中，Lilu 排在 \(names) 之前。", "Lilu precedes \(names) for this target.")
                : t("目标系统需要先加载 Lilu，再加载 \(names)。", "Load Lilu before \(names) for this target.")))
        }
        let flags = input.flags
        let quirks = (input.root["Kernel"] as? Map)?["Quirks"] as? Map
        let drives = quirks?["ThirdPartyDrives"] as? NSNumber
        let enabled = drives.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
        report.checks.append(Line(enabled ? .ok : .note, "ThirdPartyDrives", enabled
            ? t("已启用。请在目标电脑上核实 SATA TRIM 状态。", "Enabled. Check SATA TRIM on the target computer.")
            : t("未启用或缺失。若目标电脑使用兼容的第三方 SATA SSD，请核实此设置。", "Off or missing. Review this setting for a compatible third-party SATA SSD.")))
        if xe != nil {
            let csr = input.options?["csr-active-config"] as? Data
            let mask = csr?.count == 4 ? csr?.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } : nil
            let value = mask.map { String(format: "0x%X", $0) } ?? t("未知", "Unknown")
            report.checks.append(Line(.note, "csr-active-config", value + " · " +
                t("请核对目标系统的 SIP 要求。", "Check SIP requirements for the target system.")))
            let switches = ["-disablegfxfirmware", "-wex-huc-auth", "-wex-vram-auto", "-wex-hfi-sched"].map {
                $0 + " " + (flags.contains($0) ? t("开", "on") : t("关", "off"))
            }
            report.checks.append(Line(.note, t("启动参数", "Boot flags"), switches.joined(separator: " · ")))
        }
        if !BudgetPlan.valid((input.options?["boot-args"] as? String ?? "").split(whereSeparator:{ $0.isWhitespace }).map(String.init)) {
            report.checks.append(Line(.stop, "VRAM", t("请检查显存档位、手动上限及冲突参数。", "Check the working set and conflicting settings.")))
        }
        if flags.contains("-wex-hfi-sched") && (!flags.contains("-wex-hfi-enable") || flags.contains("-ctrsmt") || activeNames.contains("cputopologyrebuild.kext")) {
            report.checks.append(Line(.stop, "HFI", t("核对 HFI 依赖及旧版调度参数。", "Check HFI prerequisites and legacy topology settings.")))
        } else if flags.contains("-wex-hfi-sched") {
            report.checks.append(Line(.review, "HFI", t("请确认目标电脑的处理器支持混合核心调度。", "Verify hybrid scheduling support on the target CPU.")))
        }
        if flags.contains(where: { $0.hasPrefix("-wex-") }) &&
            !report.checks.contains(where: { $0.title == "Kernel/Add" && $0.level == .stop }) {
            report.checks.append(Line(xe == nil ? .stop : .review, "WhateverXe", xe == nil
                ? t("启动参数需要 WhateverXe，但目标系统未启用。", "Boot flags require WhateverXe, which is inactive for the target.")
                : t("请单独核对目标系统支持的驱动构建。", "Check the exact driver build separately.")))
        }
    }

    private static func identity(_ input: Input, _ l: Lang) -> Line {
        let generic = input.generic ?? [:]
        let strings = ["MLB", "SystemSerialNumber", "SystemUUID"].map { (generic[$0] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        let rom = generic["ROM"] as? Data ?? Data()
        let reserved = ["112233445566", "001122334455", "aabbccddeeff"]
        let incomplete = strings.contains { value in
            value.isEmpty || value.allSatisfy { $0 == "0" } ||
                ["FILL_ME", "YOUR_", "CHANGE_ME", "PLACEHOLDER", "XXXXXXXX"].contains(where: value.contains)
        } || UUID(uuidString: strings[2]) == nil || strings[2] == "00000000-0000-0000-0000-000000000000"
            || rom.count != 6 || Set(rom).count < 2 || reserved.contains(rom.map { String(format: "%02x", $0) }.joined())
        return Line(incomplete ? .stop : .note, "SMBIOS", incomplete
            ? l.t("身份缺失或仍为模板，请勿直接安装。", "Missing or placeholder identity. Do not install.")
            : l.t("已隐藏身份字段，未验证其归属。", "Identity values hidden. Ownership unverified."))
    }

    struct Drill: Sendable {
        let count, bytes: Int
        let inspection: EFIInspection
    }
    enum DrillError: Error { case cleanup }

    static func rehearse(_ root: URL, target: String, lang: Lang) throws -> Drill {
        try Task.checkCancellation()
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("XeDrill-" + UUID().uuidString)
        try require(!scratch.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"))
        try fm.createDirectory(at: scratch, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        let result: Drill
        do {
            let copy = scratch.appendingPathComponent("trial")
            let stats = try verifyBackup(root, into:copy)
            try Task.checkCancellation()
            let checked = try inspect(copy, target:target, lang:lang)
            try require(checked.checks.contains { $0.title == "SHA-256" && $0.level == .ok })
            result = Drill(count:stats.count, bytes:stats.bytes, inspection:checked)
        } catch {
            do { try fm.removeItem(at:scratch) } catch { throw DrillError.cleanup }
            throw error
        }
        do { try fm.removeItem(at:scratch) } catch { throw DrillError.cleanup }
        try Task.checkCancellation()
        return result
    }

    private static func verifyBackup(_ root: URL, into copy:URL? = nil) throws -> (count:Int,bytes:Int) {
        func folder(_ url:URL) throws {
            try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        for folder in [root, root.deletingLastPathComponent()] {
            let meta = try attributes(folder, folder: true)
            try require((meta[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid()
                        && ((meta[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0)
        }
        let manifest = root.appendingPathComponent("manifest.json")
        let meta = try attributes(manifest)
        try require((meta[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid()
                    && (meta[.referenceCount] as? NSNumber)?.intValue == 1)
        let document = try bytes(manifest)
        guard let json = try JSONSerialization.jsonObject(with: document) as? Map,
              let uuid = json["partition"] as? String, UUID(uuidString: uuid) != nil,
              uuid != "00000000-0000-0000-0000-000000000000",
              var listed = json["tree"] as? Map, !listed.isEmpty, listed.count <= 50_000 else { throw Failure.invalid }
        if let copy {
            try folder(copy)
            try document.write(to:copy.appendingPathComponent("manifest.json"),options:.withoutOverwriting)
        }
        var bytesLeft = 2_147_483_648
        var fileCount = 0
        func walk(_ source: URL, _ output: URL?, _ prefix: String, _ depth: Int) throws {
            try require(depth < 40)
            _ = try attributes(source, folder: true)
            if let output { try folder(output) }
            for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let key = prefix + file.lastPathComponent
                guard let entry = listed.removeValue(forKey: key) else { throw Failure.invalid }
                let dest = output?.appendingPathComponent(file.lastPathComponent)
                if entry is NSNull {
                    try walk(file, dest, key + "/", depth + 1)
                } else {
                    // The manifest is untrusted. Only open paths found on disk during this walk.
                    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                    try require(file.resolvingSymlinksInPath().path == file.standardizedFileURL.path && attrs[.type] as? FileAttributeType == .typeRegular)
                    try require((attrs[.referenceCount] as? NSNumber)?.intValue == 1)
                    let writer: FileHandle?
                    if let dest {
                        try Data().write(to:dest,options:.withoutOverwriting)
                        writer = try FileHandle(forWritingTo:dest)
                    } else { writer = nil }
                    defer { try? writer?.close() }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    var hash = SHA256()
                    while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                        try Task.checkCancellation()
                        bytesLeft -= chunk.count
                        try require(bytesLeft >= 0)
                        hash.update(data: chunk)
                        try writer?.write(contentsOf:chunk)
                    }
                    try writer?.close()
                    try require(entry as? String == hash.finalize().map { String(format: "%02x", $0) }.joined())
                    fileCount += 1
                }
            }
        }
        try walk(root.appendingPathComponent("EFI"), copy?.appendingPathComponent("EFI"), "", 0)
        try require(listed.isEmpty && fileCount > 0)
        return (fileCount,2_147_483_648 - bytesLeft)
    }

    private static func compare(_ old: Input, _ new: Input, _ l: Lang) throws -> [Line] {
        let t = l.t
        var result = [Line]()
        func equal(_ lhs: Any?, _ rhs: Any?) throws -> Bool {
            func encoded(_ value: Any?) throws -> Data {
                guard let value else { return Data() }
                return try PropertyListSerialization.data(fromPropertyList: [value], format: .xml, options: 0)
            }
            return try encoded(lhs) == encoded(rhs)
        }
        if try !equal(old.generic, new.generic) {
            result.append(Line(.stop, "PlatformInfo/Generic", t("机型或身份配置不同。切勿跨设备覆盖。", "Model or identity differs. Do not overwrite another device.")))
        }
        for group in ["Kernel", "UEFI", "ACPI"] {
            func names(_ source: Input) throws -> [String] {
                try source.entries(group).map { try relative($0.1[group == "Kernel" ? "BundlePath" : "Path"]) }
            }
            let a = try names(old), b = try names(new)
            guard try !equal(old.root[group], new.root[group]) else { continue }
            let plus = Set(b).subtracting(a), minus = Set(a).subtracting(b)
            var text = t("启用项 \(a.count) → \(b.count)", "Enabled \(a.count) → \(b.count)")
            if plus.isEmpty && minus.isEmpty {
                text += a == b ? t("，条目属性或其他设置有变化。", " · settings or entry details changed.")
                    : t("，顺序或重复项有变化。", " · order or duplicates changed.")
            } else {
                for (sign, names) in [("+", plus), ("−", minus)] where !names.isEmpty {
                    text += "  \(sign)\(names.count)"
                    let fixed = names.compactMap(known).sorted()
                    if !fixed.isEmpty { text += " " + fixed.joined(separator: ", ") }
                }
            }
            result.append(Line(.review, group, text))
        }
        if try !equal(old.root["NVRAM"], new.root["NVRAM"]) {
            var changes = [String]()
            for key in ["-wex-hfi-sched", "-wex-hfi-enable", "-wex-vram-auto", "-wex-vram-12g", "-wex-huc-auth", "-wex-vp9-vt", "-ctrsmt", "-disablegfxfirmware"]
                where old.flags.contains(key) != new.flags.contains(key) {
                changes.append((new.flags.contains(key) ? "+ " : "− ") + key)
            }
            if try !equal(old.options?["csr-active-config"], new.options?["csr-active-config"]) { changes.append("SIP") }
            result.append(Line(.review, "NVRAM", t("仅展示已知开关。", "Only known toggles are shown.") + " " + changes.joined(separator: " · ")))
        }
        let excluded = Set(["Kernel", "UEFI", "ACPI", "NVRAM"])
        func remaining(_ input: Input) -> Map {
            var root = input.root.filter { !excluded.contains($0.key) }
            if var platform = root["PlatformInfo"] as? Map {
                platform.removeValue(forKey: "Generic")
                root["PlatformInfo"] = platform
            }
            return root
        }
        if try !equal(remaining(old), remaining(new)) {
            result.append(Line(.review, t("其他设置", "Other settings"), t("其余配置有变化。请在私有副本中核对。", "Review other changes in your private copy.")))
        }
        if result.isEmpty {
            result.append(Line(.note, "config.plist", t("配置内容一致。未比较二进制文件。", "Matching configurations. Binaries were not compared.")))
        }
        return result
    }

    static func inspect(_ url: URL, against reference: URL? = nil, target: String, lang l: Lang) throws -> EFIInspection {
        let input = try Input(url)
        let scope = input.backup != nil ? l.t("备份", "Backup") : input.efi != nil ? "EFI" : input.oc != nil ? "OC" : "config.plist"
        var result = EFIInspection(scope: scope, target: target)
        result.checks.append(identity(input, l))
        try checkFiles(input, version(target), l, &result)
        if let backup = input.backup {
            do {
                let n = try verifyBackup(backup).count
                result.checks.append(Line(.ok, "SHA-256", l.t("\(n) 个文件与清单一致。恢复前另行核对目标分区。", "\(n) files match the manifest. Check the target partition separately.")))
            } catch {
                try Task.checkCancellation()
                result.checks.append(Line(.stop, "SHA-256", l.t("备份权限、清单或文件校验异常。请保留原件，暂勿恢复。", "Permissions, manifest or contents failed validation. Keep the original and pause recovery.")))
            }
        } else {
            result.checks.append(Line(.note, l.t("恢复准备", "Recovery"), l.t("选择包含 manifest.json 和 EFI 的私有备份目录，可核对完整性。", "Choose a private backup containing manifest.json and EFI to check integrity.")))
        }
        result.checks.sort { $0.level.rawValue < $1.level.rawValue }
        if let reference {
            do { result.comparison = try compare(Input(reference), input, l) }
            catch { result.comparison = [Line(.stop, l.t("无法对照", "Cannot compare"), l.t("请重新选择有效的 OpenCore 配置。", "Choose a valid OpenCore reference."))] }
        }
        return result
    }
}
