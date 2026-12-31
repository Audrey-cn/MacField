import Foundation
import CryptoKit
import MachO

// A file inventory, never dlopen, VideoToolbox or a helper launch. Only the thin
// Intel Mach-O format used by this project is supported. Treat other layouts as unknown.
struct MediaImage: Encodable, Sendable {
    enum State: String, Encodable { case missing, unreadable, unsupported, inspected }
    var state: State
    var bytes: Int?
    var sha256: String?
    var uuid: String?
    var exports: [String] = []
    var imports: [String] = []
    var loaderRelative = false

    static func read(_ url: URL, type: UInt32) -> Self {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        do {
            let info = try url.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, size <= 32 << 20 else { return Self(state: .unsupported) }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: size + 1), data.count == size else {
                return Self(state: .unreadable)
            }
            return inspect(data, type: type)
        } catch CocoaError.fileReadNoSuchFile { return Self(state: .missing) }
          catch CocoaError.fileNoSuchFile { return Self(state: .missing) }
          catch { return Self(state: .unreadable) }
    }

    static func inspect(_ data: Data, type: UInt32) -> Self {
        var image = Self(state: .unsupported, bytes: data.count,
                         sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        // Offsets refer to a standalone image. Never bind unaligned external memory.
        return data.withUnsafeBytes { raw in
            func value<T>(_ offset: Int, _: T.Type) -> T? {
                guard offset >= 0, offset <= raw.count - MemoryLayout<T>.size else { return nil }
                return raw.loadUnaligned(fromByteOffset: offset, as: T.self)
            }
            func name(_ offset: Int, end: Int) -> String? {
                guard offset < end, end <= raw.count,
                      let stop = raw[offset..<min(offset + 256, end)].firstIndex(of: 0) else { return nil }
                return String(decoding: raw[offset..<stop], as: UTF8.self)
            }
            guard let header = value(0, mach_header_64.self), header.magic == MH_MAGIC_64,
                  header.cputype == CPU_TYPE_X86_64, header.filetype == type else { return image }
            var offset = MemoryLayout<mach_header_64>.size
            let end = offset + Int(header.sizeofcmds)
            guard end <= raw.count, header.ncmds <= 4096 else { return image }
            var table: symtab_command?
            var id: String?
            var relative = false
            for _ in 0..<header.ncmds {
                guard let command = value(offset, load_command.self), command.cmdsize >= 8 else { return image }
                let next = offset + Int(command.cmdsize)
                guard next <= end else { return image }
                switch command.cmd {
                case UInt32(LC_SYMTAB):
                    guard table == nil, command.cmdsize >= MemoryLayout<symtab_command>.size else { return image }
                    table = value(offset, symtab_command.self)
                case UInt32(LC_UUID):
                    guard command.cmdsize >= MemoryLayout<uuid_command>.size,
                          let uuid = value(offset, uuid_command.self) else { return image }
                    id = UUID(uuid: uuid.uuid).uuidString
                case UInt32(LC_LOAD_DYLIB):
                    guard command.cmdsize >= MemoryLayout<dylib_command>.size,
                          let load = value(offset, dylib_command.self) else { return image }
                    let path = name(offset + Int(load.dylib.name.offset), end: next)
                    if path == "@loader_path/libVDBox.dylib" { relative = true }
                default: break
                }
                offset = next
            }
            guard offset == end, let table, table.nsyms > 0, table.nsyms <= 200_000 else { return image }
            let strings = Int(table.stroff)
            let limit = strings + Int(table.strsize)
            let stride = MemoryLayout<nlist_64>.size
            guard limit <= raw.count, strings >= end, Int(table.symoff) >= end,
                  Int(table.symoff) + Int(table.nsyms) * stride <= raw.count else { return image }
            var exported = Set<String>()
            var imported = Set<String>()
            for i in 0..<Int(table.nsyms) {
                guard let symbol = value(Int(table.symoff) + i * stride, nlist_64.self) else { return image }
                let flags = Int32(symbol.n_type)
                guard flags & (N_EXT | N_PEXT | N_STAB) == N_EXT else { continue }
                let start = strings + Int(symbol.n_un.n_strx)
                guard start < limit else { return image }
                guard let entry = name(start, end: limit),
                      entry.hasPrefix("_vdbox_") || entry == "_AVD_CreateAVDAccelerator" ||
                      entry == "_AVD_DestroyAVDAccelerator" else { continue }
                if flags & N_TYPE == N_SECT { exported.insert(String(entry.dropFirst())) }
                if flags & N_TYPE == N_UNDF { imported.insert(String(entry.dropFirst())) }
            }
            image.state = .inspected
            image.uuid = id
            image.loaderRelative = relative
            image.exports = exported.sorted()
            image.imports = imported.sorted()
            return image
        }
    }

    var codecs: [String] {
        let base = ["create", "decode_packet", "destroy", "last_error", "reset"]
        return ["AV1", "VP9", "HEVC"].filter { codec in
            let functions = codec == "AV1" ? base + ["feed_config"] : base
            return functions.allSatisfy { exports.contains("vdbox_\(codec.lowercased())_\($0)") }
        }
    }

    func summary(_ l: Lang) -> String {
        switch state {
        case .missing: return l.t("未找到", "Not found")
        case .unreadable: return l.t("无法读取", "Unreadable")
        case .unsupported: return l.t("无法确认格式或符号", "Format or symbols unknown")
        case .inspected:
            let labels = codecs.isEmpty ? l.t("接口不完整", "Incomplete API") : codecs.joined(separator: " · ")
            return labels + "  /  " + l.t("\(exports.count) 个导出", "\(exports.count) exports")
        }
    }
}

struct MediaAudit: Encodable, Sendable {
    enum Difference: String, Encodable { case unknown, sameFile, sameExports, differentExports }
    enum Link: String, Encodable { case unknown, noLink, missingInterfaces, linkedOnDisk }
    let system, app, userBin, driver, helper, userHelper, backup: MediaImage
    let vp9BootFlag: Bool?
    let appSource: String
    let systemLink, appLink, userLink: Link
    let comparison: Difference
    let onlyInApp, onlyInSystem: [String]
    let runtimeTested = false
    let backupVerified = false

    struct Protection: Encodable, Sendable {
        let hold: Bool
        let resets24h: Int?
        var paused: Bool { hold || resets24h != 0 }
        func label(_ l: Lang) -> String {
            if hold { return l.t("已暂停测试，存在停测标记或无法核对其状态。", "Tests paused. A hold is present or cannot be checked.") }
            guard let count = resets24h else { return l.t("无法读取 GPU 报告，测试已暂停。", "GPU reports unavailable. Tests paused.") }
            if count > 0 { return l.t("近 24 小时有 \(count) 份 GPU 报告新建或更新，测试已暂停。",
                                      "Tests paused. \(count) GPU reports created or updated in 24h.") }
            return l.t("未发现停测标记，近 24 小时没有 GPU 报告新建或更新。其他测试条件请查看本机能力。",
                       "No hold or GPU report changes found in 24h. See capabilities for other requirements.")
        }
    }
    var protection: Protection? {
        didSet { testingPaused = protection?.paused }
    }
    private(set) var testingPaused: Bool?

    static func link(_ client: MediaImage, to library: MediaImage, driver: Bool) -> Link {
        guard client.state == .inspected else { return .unknown }
        guard client.loaderRelative else { return .noLink }
        guard library.state == .inspected else { return .unknown }
        let required = ["vdbox_create", "vdbox_decode_packet", "vdbox_destroy", "vdbox_last_error"]
        guard required.allSatisfy(client.imports.contains), client.imports.allSatisfy(library.exports.contains),
              !driver || (client.exports.contains("AVD_CreateAVDAccelerator") &&
                          client.exports.contains("AVD_DestroyAVDAccelerator") && library.codecs.contains("VP9"))
        else { return .missingInterfaces }
        return .linkedOnDisk
    }

    init(system: MediaImage, app: MediaImage, userBin: MediaImage, driver: MediaImage, helper: MediaImage,
         backup: MediaImage, vp9BootFlag: Bool?, appSource: String,
         userHelper: MediaImage = .init(state: .missing)) {
        self.system = system
        self.app = app
        self.userBin = userBin
        self.driver = driver
        self.helper = helper
        self.userHelper = userHelper
        self.backup = backup
        self.vp9BootFlag = vp9BootFlag
        self.appSource = appSource
        systemLink = Self.link(driver, to: system, driver: true)
        appLink = Self.link(helper, to: app, driver: false)
        userLink = Self.link(userHelper, to: userBin, driver: false)
        let comparable = app.state == .inspected && system.state == .inspected &&
            !app.exports.isEmpty && !system.exports.isEmpty
        onlyInApp = comparable ? app.exports.filter { !system.exports.contains($0) } : []
        onlyInSystem = comparable ? system.exports.filter { !app.exports.contains($0) } : []
        if !comparable { comparison = .unknown }
        else if app.sha256 != nil && app.sha256 == system.sha256 { comparison = .sameFile }
        else { comparison = onlyInApp.isEmpty && onlyInSystem.isEmpty ? .sameExports : .differentExports }
    }

    static func helperLink(in bundle: URL) -> Link {
        let folder = bundle.appendingPathComponent("Contents/Helpers")
        let library = MediaImage.read(folder.appendingPathComponent("libVDBox.dylib"), type: UInt32(MH_DYLIB))
        let tool = MediaImage.read(folder.appendingPathComponent("vdbox-y4m"), type: UInt32(MH_EXECUTE))
        return link(tool, to: library, driver: false)
    }

    static func capture() -> Self {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let bundle = Bundle.main.bundleURL
        let adjacent = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() ?? bundle
        let candidates = [
            ("adjacent", adjacent.appendingPathComponent("XeControl.app")),
            ("userApplications", home.appendingPathComponent("Applications/XeControl.app")),
            ("applications", URL(fileURLWithPath: "/Applications/XeControl.app"))
        ]
        let location = bundle.pathExtension == "app" ? ("running", bundle) :
            candidates.first { FileManager.default.fileExists(atPath: $0.1.path) } ?? ("notFound", candidates[1].1)
        let boot = sys("kern.bootargs")
        let flag = boot == "Unavailable" ? nil : boot.split(whereSeparator: { $0.isWhitespace }).contains("-wex-vp9-vt")
        let driverName = "AppleIntelTGLGraphicsVADriver"
        let va = URL(fileURLWithPath: "/Library/GPUBundles/\(driverName).bundle/Contents/MacOS")
        let helpers = location.1.appendingPathComponent("Contents/Helpers")
        func library(_ folder: URL) -> MediaImage {
            MediaImage.read(folder.appendingPathComponent("libVDBox.dylib"), type: UInt32(MH_DYLIB))
        }
        return Self(system: library(va), app: library(helpers), userBin: library(home.appendingPathComponent("bin")),
                    driver: .read(va.appendingPathComponent(driverName), type: UInt32(MH_BUNDLE)),
                    helper: .read(helpers.appendingPathComponent("vdbox-y4m"), type: UInt32(MH_EXECUTE)),
                    backup: .read(va.appendingPathComponent(driverName + "_orig"), type: UInt32(MH_BUNDLE)),
                    vp9BootFlag: flag, appSource: location.0,
                    userHelper: .read(home.appendingPathComponent("bin/vdbox-y4m"), type: UInt32(MH_EXECUTE)))
    }

    func linkLabel(_ link: Link, _ lang: Lang) -> String {
        switch link {
        case .linkedOnDisk: return lang.t("已核对文件依赖", "File dependency found")
        case .missingInterfaces: return lang.t("缺少所需接口", "Required APIs missing")
        case .noLink: return lang.t("未发现同目录依赖", "No adjacent library link")
        case .unknown: return lang.t("依赖待确认", "Dependency unknown")
        }
    }

    func comparisonText(_ l: Lang) -> String {
        switch comparison {
        case .unknown: return l.t("两份库暂时无法比较", "Both libraries needed for comparison")
        case .sameFile: return l.t("两份库字节一致", "Library files match byte for byte")
        case .sameExports: return l.t("文件不同，导出接口相同", "Different files, matching exports")
        case .differentExports: return l.t("系统和 App 导出接口不同", "System and app exports differ")
        }
    }

    func backupText(_ l: Lang) -> String {
        if driver.state == .missing && backup.state == .missing && system.state == .missing {
            return l.t("未检测到 Intel VA 组件。", "No Intel VA components detected.")
        }
        if backup.state == .inspected && !backup.loaderRelative && backup.sha256 != driver.sha256 &&
            backup.exports.contains("AVD_CreateAVDAccelerator") && backup.exports.contains("AVD_DestroyAVDAccelerator") {
            return l.t("发现原件候选，恢复前需核对来源和系统版本。", "Backup candidate present. Verify its source and OS build before restoring.")
        }
        return l.t("无可确认的原件，请先找回匹配的驱动安装包。", "No identifiable original. Locate the matching driver installer first.")
    }

    func report(_ l: Lang = .systemDefault) -> String {
        let flag = vp9BootFlag.map { $0 ? l.t("已配置", "configured") : l.t("未配置", "off") } ?? "?"
        var lines = [
            comparisonText(l),
            "VA  \(system.summary(l))  \(system.uuid ?? "—")",
            "App  \(app.summary(l))  \(app.uuid ?? "—")",
            "~/bin  \(userBin.summary(l))  \(userBin.uuid ?? "—")  ·  \(linkLabel(userLink, l))",
            "-wex-vp9-vt \(flag)  ·  VA \(linkLabel(systemLink, l))  ·  App \(linkLabel(appLink, l))"
        ]
        if !onlyInApp.isEmpty {
            lines.append(l.t("仅 App 导出  ", "App only  ") + onlyInApp.joined(separator: ", "))
        }
        if !onlyInSystem.isEmpty {
            lines.append(l.t("仅系统库导出  ", "VA only  ") + onlyInSystem.joined(separator: ", "))
        }
        if let protection { lines.insert(protection.label(l), at: 0) }
        lines.append(backupText(l))
        lines.append(l.t("只读文件检查，未验证运行时选路、解码或稳定性。", "Read-only file check. Runtime routing, decoding and stability untested."))
        return lines.joined(separator: "\n")
    }

    func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let bytes = try? encoder.encode(self) else { return #"{"error":"encoding_failed"}"# }
        return String(decoding: bytes, as: UTF8.self)
    }
}
