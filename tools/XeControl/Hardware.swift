import ColorSync
import Foundation
import Metal
import IOKit

let flags = ["-disablegfxfirmware", "-wex-vram-auto", "-wex-vram-12g", "-wex-huc-auth", "-ctrsmt"]
func arguments(_ value: String) -> Set<String> {
    Set(value.split(whereSeparator: { $0.isWhitespace }).map(String.init))
}

func sys(_ key: String) -> String {
    var count = 0
    guard sysctlbyname(key, nil, &count, nil, 0) == 0, count > 0 else { return "Unavailable" }
    var bytes = [UInt8](repeating: 0, count: count)
    guard sysctlbyname(key, &bytes, &count, nil, 0) == 0 else { return "Unavailable" }
    if key == "debug.xe_power_limit_w" {
        guard count == 4 else { return "Unavailable" }
        return String(Data(bytes).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
    }
    if key == "debug.xe_pkg_energy_uj" {
        guard count == 8 else { return "Unavailable" }
        return String(Data(bytes).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
    }
    if key.hasPrefix("hw."), count == 4 {
        return String(Data(bytes).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}

func probe(_ data: Data?) -> String {
    guard let data, data.count >= 68 else { return "TGLHuCProbe unavailable or incomplete" }
    func word(_ index: Int) -> UInt32 {
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self).littleEndian }
    }
    let status = word(12)
    let kernel = (status >> 8) & 255
    func result(_ index: Int) -> String {
        String(format: "0x%08X", word(index)) + (word(index) == 0xF0000000 ? " OK" : "")
    }
    return String(format: "GUC_STATUS 0x%08X  auth %u  bootrom 0x%02X  ukernel 0x%02X",
                  status, status >> 30, (status >> 1) & 127, kernel)
        + (kernel == 240 ? " READY" : "")
        + "\nCTB \(result(13))  HuC Auth \(result(14))"
        + String(format: "\n0xC1DC 0x%08X  bit 0 = %u", word(15), word(15) & 1)
}

struct TrimReading: Sendable {
    let bus: String
    let disk: String
    let enabled: Bool?

    static func parse(_ data: Data) -> [Self] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var drives = [Self]()
        func visit(_ value: Any) {
            if let item = value as? [String: Any] {
                for (key, bus) in [("spsata_trim_support", "SATA"), ("spnvme_trim_support", "NVMe")] {
                    guard let field = item[key] else { continue }
                    let state: Bool?
                    switch String(describing: field).lowercased() {
                    case "yes", "true", "1", "sp_yes": state = true
                    case "no", "false", "0", "sp_no": state = false
                    default: state = nil
                    }
                    drives.append(Self(bus: bus, disk: item["_name"] as? String ?? "Disk", enabled: state))
                }
                item.values.forEach(visit)
            } else if let list = value as? [Any] { list.forEach(visit) }
        }
        visit(root)
        return drives.sorted { ($0.bus,$0.disk) < ($1.bus,$1.disk) }
    }

    static func read() -> [Self] {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPSerialATADataType", "SPNVMeDataType", "-json", "-timeout", "8"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? parse(bytes) : []
    }
}

func trimStatus(_ drives: [TrimReading] = TrimReading.read()) -> String {
    if drives.isEmpty { return "TRIM unavailable" }
    return drives.map { "\($0.bus) TRIM \($0.disk) \($0.enabled.map { $0 ? "Yes" : "No" } ?? "Unknown")" }
        .joined(separator: "\n")
}

func processorStatus() -> String {
    "Physical \(sys("hw.physicalcpu"))  Logical \(sys("hw.logicalcpu"))  hw.nperflevels \(sys("hw.nperflevels"))"
}

func status(drives: [TrimReading] = TrimReading.read(), properties: [String: Any] = gpuProperties(), awdl: String = awdlState()) -> String {
    let gpu = MTLCreateSystemDefaultDevice()
    let working = gpu.map { "\($0.recommendedMaxWorkingSetSize >> 20) MB" } ?? "Unavailable"
    let metal = gpu.map { $0.supportsFamily(.metal3) ? "Yes" : "No" } ?? "Unavailable"
    guard XeHost.current.isIntel else {
        return """
        macOS \(sys("kern.osproductversion"))
        \(XeHost.current.label) · \(sys("machdep.cpu.brand_string"))
        \(processorStatus())
        RAM \(ProcessInfo.processInfo.physicalMemory >> 30) GB
        GPU \(gpu?.name ?? "Unavailable")
        Working set \(working)  Metal 3 \(metal)
        \(airDropStatus(awdl))
        \(trimStatus(drives))
        """
    }
    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    defer { IOObjectRelease(root) }
    func property(_ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(root, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    func memory(_ name: String) -> String {
        if let n = property(name) as? NSNumber { return "\(n) MB" }
        if let bytes = property(name) as? Data, bytes.count >= 4 {
            return "\(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) MB"
        }
        return "Unavailable"
    }
    let args = sys("kern.bootargs")
    let enabled = arguments(args)
    return """
    macOS \(sys("kern.osproductversion"))
    \(sys("machdep.cpu.brand_string"))
    \(String(cString: xeTopology()))
    SMC \(String(cString: xeSMCSensors()))
    \(processorStatus())
    RAM \(ProcessInfo.processInfo.physicalMemory >> 30) GB
    GPU \(gpuLabel(gpu?.name, properties: properties))
    Working set \(working)  Metal 3 \(metal)
    TGLMaxGPUPhysMB \(memory("TGLMaxGPUPhysMB"))
    TGLVRAMUnlockMB \(memory("TGLVRAMUnlockMB"))
    \(probe(property("TGLHuCProbe") as? Data))
    \(hfiStatus(properties))
    \(airDropStatus(awdl))
    \(mediaExtensionStatus())
    \(trimStatus(drives))
    \(flags.map { "\($0)  \(args == "Unavailable" ? args : enabled.contains($0) ? "On" : "Off")" }.joined(separator: "\n"))
    """
}

func driverBudgetMB(_ key:String = "TGLVRAMUnlockMB") -> Int? {
    guard XeHost.current.isIntel else { return nil }
    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    guard root != 0 else { return nil }
    defer { IOObjectRelease(root) }
    let v = IORegistryEntryCreateCFProperty(root,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
    if let n = v as? NSNumber { return n.intValue }
    if let d = v as? Data, d.count == 4 { return Int(d.withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) }) }
    return nil
}

// MARK: - HiDPI (2x supersampled modes) via the standard macOS display override
import CoreGraphics

/// Adds HiDPI (Retina-style) scaled modes to an identified display using the
/// /Library/Displays override mechanism. Pure data file: no kext, no SIP change,
/// removable at any time. Only files carrying our marker are ever replaced or deleted.
enum HiDPIOverride {
    static let marker = "XeControl HiDPI"
    typealias Size = DisplayResolution.Size

    struct Target: Equatable, Sendable {
        let id: CGDirectDisplayID
        let vendor, product: UInt32
        let native: Size
        let panelUUID: UUID?
    }

    // macOS indexes an override by vendor + product, never by connector or serial.
    static func target(_ screen: DisplayResolution.ScreenListing,
                       in inventory: [DisplayResolution.ScreenListing], verifiedPanel: Size? = nil) -> Target? {
        guard screen.role == .independent, !screen.mirrored, screen.current != nil,
              screen.reference != .unconfirmed, screen.native.width > 0, screen.native.height > 0,
              let vendor = UInt32(screen.vendorHex,radix:16), ![0,0xffff_ffff,0x5845].contains(vendor),
              let product = UInt32(screen.modelHex,radix:16), product != 0, product != .max,
              inventory.filter({ $0.vendorHex == screen.vendorHex && $0.modelHex == screen.modelHex })
                .map(\.id) == [screen.id] else { return nil }
        if screen.isBuiltin {
            // Only a uniquely identified, non-Apple Intel panel with matching
            // EDID and native timing is eligible. Never guess from desktop size.
            guard vendor != 0x610, screen.reference == .native, verifiedPanel == screen.native,
                  screen.canReselectCurrent, DisplayResolution.panelKey(screen,in:inventory) != nil else { return nil }
        }
        return Target(id:screen.id,vendor:vendor,product:product,native:screen.native,panelUUID:screen.panelUUID)
    }

    static func liveTarget(_ id: CGDirectDisplayID) -> Target? {
        let screens = DisplayResolution.listScreens()
        guard let screen = screens.first(where:{ $0.id == id }) else { return nil }
        return verifiedTarget(screen,in:screens)
    }

    static func verifiedTarget(_ screen: DisplayResolution.ScreenListing,
                               in screens: [DisplayResolution.ScreenListing]) -> Target? {
        guard XeHost.current.isIntel,
              let panel = DisplayResolution.preferredTiming(on:screen.id, includeBuiltin:true),
              let candidate = target(screen,in:screens,verifiedPanel:panel) else { return nil }
        // A stock 1x panel can also advertise a few very small 2x modes
        // once global HiDPI is enabled, even after its override was removed.
        if screen.isBuiltin, state(candidate) == .absent,
           !hasMissingSizes(candidate,on:screen) { return nil }
        return candidate
    }

    static func hasMissingSizes(_ target: Target, on screen: DisplayResolution.ScreenListing) -> Bool {
        let existing = Set(screen.selectableModes().filter { $0.safe && $0.isHiDPI }.map(\.size))
        return sizes(target).contains { !existing.contains($0) }
    }

    static func mainTarget() -> Target? { liveTarget(CGMainDisplayID()) }

    static func sizes(_ t: Target) -> [Size] {
        let n = t.native
        guard (1...Int(UInt32.max)).contains(n.width), (1...Int(UInt32.max)).contains(n.height) else { return [] }
        // Fit a 2× backing within 5120 × 2880. Keep the physical aspect even on 16:10 panels.
        // Keep exact aspect steps. macOS decides which requested modes become selectable.
        let widths = [1280,1440,1536,1600,1680,1728,1920,2016,2048,2112,2208,2240,2304,2400,2560,n.width]
        let exact = Set(widths).compactMap { w -> Size? in
            guard w <= 2560, w.isMultiple(of:2), (w * n.height).isMultiple(of:2 * n.width) else { return nil }
            let h = w * n.height / n.width
            let size = Size(w,h)
            return (480...1440).contains(h) && size.matches(n) ? size : nil
        }.sorted { $0.width < $1.width }
        if !exact.isEmpty { return exact }
        // Round to even pixels only when the standard widths cannot fit exactly.
        let limit = min(2560, 1440 * n.width / n.height) / 2 * 2
        return Set(widths + [limit]).compactMap { w -> Size? in
            guard w > 0, w <= limit, w.isMultiple(of:2) else { return nil }
            let h = (w * n.height + n.width) / (2 * n.width) * 2
            let size = Size(w,h)
            return (480...1440).contains(h) && size.matches(n) ? size : nil
        }.sorted { $0.width < $1.width }
    }
    static func directory(_ t: Target) -> String {
        "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-" + String(t.vendor, radix: 16)
    }
    static func path(_ t: Target) -> String {
        directory(t) + "/DisplayProductID-" + String(t.product, radix: 16)
    }
    static func payload(_ t: Target) -> Data? {
        func be(_ values: [UInt32]) -> Data {
            var data = Data()
            for v in values { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
            return data
        }
        let logical = sizes(t)
        guard !logical.isEmpty else { return nil }
        // 16:10 also has two useful 1× desktops above the 2880-pixel backing limit.
        let standard = logical + [Size(2400,1500),Size(2560,1600)].filter {
            $0.width * t.native.height == $0.height * t.native.width
        }
        let entries = logical.map { be([UInt32($0.width*2),UInt32($0.height*2),1,0x200000]) }
                    + logical.map { be([UInt32($0.width*2),UInt32($0.height*2)]) }
                    + standard.map { be([UInt32($0.width),UInt32($0.height)]) }
        let dict: [String: Any] = [
            "DisplayProductID": Int(t.product), "DisplayVendorID": Int(t.vendor),
            "XeControlOverride": marker, "scale-resolutions": entries,
        ]
        return try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
    enum State: Equatable { case absent, ours, foreign }
    static func state(_ t: Target) -> State {
        var info = stat()
        guard lstat(path(t), &info) == 0 else { return errno == ENOENT ? .absent : .foreign }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .foreign }
        guard let data = FileManager.default.contents(atPath:path(t)) else { return .foreign }
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              dict["DisplayVendorID"] as? Int == Int(t.vendor),
              dict["DisplayProductID"] as? Int == Int(t.product),
              (dict["XeControlOverride"] as? String ?? dict["DisplayProductName"] as? String) == marker else { return .foreign }
        return .ours
    }
    static func hiDPIModeCount(_ id: CGDirectDisplayID = CGMainDisplayID()) -> Int {
        guard let screen = DisplayResolution.listScreens().first(where:{ $0.id == id }) else { return 0 }
        return Set(screen.selectableModes().filter(\.isHiDPI).map(\.size)).count
    }
    static func active() -> Bool {
        guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) else { return false }
        return mode.pixelWidth > mode.width
    }
    /// Shell commands for an administrator-privileged install. The payload is staged in a private temp file.
    static let resolutionDomain = "/Library/Preferences/com.apple.windowserver"
    static func installCommand(_ t: Target, staged: String) -> String {
        let p = path(t)
        let input = staged.replacingOccurrences(of:"'",with:"'\\''")
        return """
        /bin/mkdir -p '\(directory(t))' && /bin/test ! -e '\(p)' && /bin/test ! -L '\(p)' || exit 1
        tmp=$(/usr/bin/mktemp '\(directory(t))/.xe-hidpi.XXXXXXXX') || exit 1
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/install -o root -g wheel -m 644 '\(input)' "$tmp" &&
        /usr/bin/defaults write \(resolutionDomain) DisplayResolutionEnabled -bool YES &&
        /bin/test ! -d '\(p)' && /bin/ln -h "$tmp" '\(p)'
        """
    }
    // Add modes only to our own unmodified subsets. Preserve custom timings.
    static func canUpgrade(_ t: Target, previous: Data) -> Bool {
        guard let data = payload(t),
              let old = (try? PropertyListSerialization.propertyList(from:previous,format:nil)) as? [String:Any],
              let new = (try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any],
              Set(old.keys) == Set(new.keys), old["XeControlOverride"] as? String == marker,
              old["DisplayVendorID"] as? Int == Int(t.vendor), old["DisplayProductID"] as? Int == Int(t.product),
              let existing = old["scale-resolutions"] as? [Data],
              let requested = new["scale-resolutions"] as? [Data] else { return false }
        return !existing.isEmpty && Set(existing).isStrictSubset(of:Set(requested))
    }

    static func needsUpdate(_ t: Target) -> Bool {
        guard let previous = FileManager.default.contents(atPath:path(t)) else { return false }
        return canUpgrade(t,previous:previous)
    }

    static func updateCommand(_ t: Target, staged: String, previous: String) -> String {
        let p = path(t)
        let input = staged.replacingOccurrences(of:"'",with:"'\\''")
        let old = previous.replacingOccurrences(of:"'",with:"'\\''")
        return """
        tmp=$(/usr/bin/mktemp '\(directory(t))/.xe-hidpi.XXXXXXXX') || exit 1
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/install -o root -g wheel -m 644 '\(input)' "$tmp" &&
        /bin/test ! -L '\(p)' && /usr/bin/cmp -s '\(old)' '\(p)' &&
        /bin/mv -f "$tmp" '\(p)'
        """
    }
    static func removeCommand(_ t: Target, staged: String) -> String {
        let input = staged.replacingOccurrences(of:"'",with:"'\\''")
        let p = path(t)
        return "/bin/test ! -L '\(p)' && /usr/bin/cmp -s '\(input)' '\(p)' && /bin/rm '\(p)'"
    }

    static func report() -> String {
        guard let t = mainTarget() else { return "HiDPI override: the main display is not eligible for an override; nothing to configure." }
        let st = state(t)
        let label: String
        switch st {
        case .absent: label = "not installed"
        case .ours: label = hiDPIModeCount() > 0 ? "installed" : "installed (no 2x modes detected yet)"
        case .foreign: label = "a different override exists; left untouched"
        }
        return """
        Display \(String(t.vendor, radix: 16)):\(String(t.product, radix: 16))  override: \(label)
        High-density modes listed by macOS: \(hiDPIModeCount())  ·  current mode HiDPI: \(active() ? "yes" : "no")
        File: \(path(t))
        """
    }
    static func apply(enable: Bool) throws -> String {
        func failure(_ message: String) -> NSError {
            NSError(domain:"XeControl.HiDPI", code:1, userInfo:[NSLocalizedDescriptionKey:message])
        }
        guard let t = mainTarget() else { throw failure("The main display is not eligible for an override; nothing changed.") }
        guard geteuid() == 0 else {
            throw failure("Administrator permission required; no changes made. Run:\nsudo xecontrol hidpi \(enable ? "enable" : "disable")")
        }
        let current = state(t)
        if enable {
            if current == .foreign { throw failure("A different override already exists at \(path(t)); left untouched.") }
            if current == .ours && !needsUpdate(t) { return "XeControl HiDPI override already installed or customized. No change." }
            guard let data = payload(t) else { throw failure("Could not build the override.") }
            do {
                let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try data.write(to: staged, options: .withoutOverwriting)
                defer { try? FileManager.default.removeItem(at: staged) }
                let command = Process()
                command.executableURL = URL(fileURLWithPath:"/bin/sh")
                let previous = staged.appendingPathExtension("previous")
                defer { try? FileManager.default.removeItem(at:previous) }
                if current == .ours {
                    let old = try Data(contentsOf:URL(fileURLWithPath:path(t)))
                    guard canUpgrade(t,previous:old) else { throw failure("Configuration changed.") }
                    try old.write(to:previous,options:.withoutOverwriting)
                    command.arguments = ["-c",updateCommand(t,staged:staged.path,previous:previous.path)]
                } else {
                    command.arguments = ["-c",installCommand(t,staged:staged.path)]
                }
                try command.run()
                command.waitUntilExit()
                guard command.terminationStatus == 0 else { throw failure("Could not install the override.") }
            } catch { throw failure("Write failed: \(error.localizedDescription)") }
            return "HiDPI override installed. Save your work and restart to list the new modes in System Settings › Displays."
        }
        switch current {
        case .absent: return "No XeControl HiDPI override is installed."
        case .foreign: throw failure("The override at \(path(t)) is not ours; left untouched.")
        case .ours:
            do { try FileManager.default.removeItem(atPath: path(t)) } catch { throw failure("Remove failed: \(error.localizedDescription)") }
            return "HiDPI override removed. Save your work and restart to return to the original mode list."
        }
    }
}

// MARK: - System display inventory
enum DisplayResolution {
    struct Size: Hashable, Identifiable, Sendable {
        let width, height: Int
        init(_ w: Int, _ h: Int) { width = w; height = h }
        var id: String { "\(width)x\(height)" }
        var label: String { "\(width) × \(height)" }
        var area: Int { width * height }
        func matches(_ other: Size) -> Bool {
            abs(Double(width * other.height) / Double(max(1, height * other.width)) - 1) <= 0.01
        }
        func larger(than other: Size) -> Bool { width > other.width && height > other.height }
    }

    struct Record: Sendable {
        let size, pixels: Size
        let milliHz: Int
        let flags: UInt32, mode: Int32
        let usable: Bool
        fileprivate var pairedBacking = false
        var safe: Bool { usable && (flags & 3 == 3 || pairedBacking) && flags & 0x18E0 == 0 }
        init(_ size: Size, _ pixels: Size, _ hz: Double, _ flags: UInt32, _ mode: Int32, _ usable: Bool = true) {
            self.size = size; self.pixels = pixels
            milliHz = hz.isFinite && hz > 0 && hz < 10_000 ? Int((hz * 1000).rounded()) : 0
            self.flags = flags; self.mode = mode; self.usable = usable
        }
        init(_ m: CGDisplayMode) {
            self.init(Size(m.width,m.height), Size(m.pixelWidth,m.pixelHeight), m.refreshRate,
                      m.ioFlags, m.ioDisplayModeID, m.isUsableForDesktopGUI())
        }
    }

    struct ModeChoice: Identifiable, Equatable, Sendable {
        let displayID: CGDirectDisplayID
        let modeID: Int32
        let size, pixels: Size
        let milliHz: Int
        let isNative, isExtended, matchesNativeAspect: Bool
        let safe: Bool
        var width: Int { size.width }
        var height: Int { size.height }
        var pixelWidth: Int { pixels.width }
        var pixelHeight: Int { pixels.height }
        var isHiDPI: Bool { pixelWidth == width * 2 && pixelHeight == height * 2 }
        var group: String { "\(size.id)-\(pixels.id)" }
        var id: String { "\(displayID)-\(group)-\(milliHz)" }
        var sizeLabel: String { size.label }
        func areaGainPercent(relativeTo base: Size) -> Int {
            Int(((Double(size.area) / Double(max(1,base.area)) - 1) * 100).rounded())
        }
        var hz: String {
            let n = String(1000 + milliHz % 1000)
            let fraction = n.suffix(3).reversed().drop(while: { $0 == "0" }).reversed()
            return String(milliHz / 1000) + (fraction.isEmpty ? "" : "." + String(fraction))
        }
        func matches(_ record: Record) -> Bool {
            record.size == size && record.pixels == pixels && record.milliHz == milliHz
        }
    }

    enum Role: String, Codable, Sendable { case independent, source, follower, unresolved }

    // Preserve every online endpoint. In a mirror set only the source
    // may expose an active, independently readable CGDisplayMode.
    struct Output: Sendable {
        let id, source: CGDirectDisplayID
        let mirrored, active, main: Bool
        let mode: Record?

        func role(in outputs:[Output]) -> Role {
            if source != 0 && source != id { return .follower }
            guard active, source == 0 else { return .unresolved }
            let receives = outputs.contains { $0.id != id && $0.source == id }
            if mirrored && receives { return .source }
            return mirrored || receives ? .unresolved : .independent
        }
    }

    static func online() -> [Output]? {
        func ids() -> [CGDirectDisplayID]? {
            var count: UInt32 = 0
            guard CGGetOnlineDisplayList(0,nil,&count) == .success, count > 0, count <= 128 else { return nil }
            var ids = [CGDirectDisplayID](repeating:0,count:Int(count))
            guard CGGetOnlineDisplayList(UInt32(ids.count),&ids,&count) == .success, Int(count) == ids.count,
                  !ids.contains(0), Set(ids).count == ids.count else { return nil }
            return ids
        }
        guard let first = ids() else { return nil }
        let outputs = first.map { d -> Output in
            let mode = CGDisplayCopyDisplayMode(d).map(Record.init)
            let usable = mode.flatMap { min($0.size.width,$0.size.height,$0.pixels.width,$0.pixels.height) > 0 ? $0 : nil }
            return Output(id:d,source:CGDisplayMirrorsDisplay(d),mirrored:CGDisplayIsInMirrorSet(d) != 0,
                          active:CGDisplayIsActive(d) != 0,main:CGDisplayIsMain(d) != 0,mode:usable)
        }
        guard ids() == first, outputs.allSatisfy({
            CGDisplayMirrorsDisplay($0.id) == $0.source &&
            (CGDisplayIsInMirrorSet($0.id) != 0) == $0.mirrored &&
            (CGDisplayIsActive($0.id) != 0) == $0.active
        }) else { return nil }
        return outputs
    }

    struct ResolutionRow: Identifiable, Sendable {
        let size: Size
        let choice: ModeChoice
        let inset: Bool
        let hiDPI: Bool
        var exactKey: String {
            "\(size.id)|\(choice.pixels.id)|\(choice.milliHz)|\(hiDPI ? 2 : 1)|system|\(inset ? 1 : 0)"
        }
        var id: String { exactKey }
    }

    enum Reference: String, Sendable {
        case native, preferred, systemDefault, unconfirmed
    }

    struct ScreenListing: Identifiable, Equatable, Sendable {
        let displayID: CGDirectDisplayID
        let vendorHex, modelHex: String
        // Transient hot-plug check only. Never include a panel serial in reports or preferences.
        let serial: UInt32
        let panelUUID: UUID?
        let isBuiltin, mirrored: Bool
        let mirrorSource: CGDirectDisplayID
        let native, standard: Size
        let reference: Reference
        let current: ModeChoice?
        let role: Role
        var editable: Bool { current != nil && (role == .source || role == .independent) }
        let choices: [ModeChoice]
        let canReselectCurrent: Bool
        let restricted: [Size]
        var id: CGDirectDisplayID { displayID }
        var missingModel: Bool { !isBuiltin && vendorHex == "0" && modelHex == "0" }
        var follows: Bool { mirrorSource != kCGNullDirectDisplay && mirrorSource != id }
        func samePanel(as other: ScreenListing) -> Bool {
            id == other.id && vendorHex == other.vendorHex && modelHex == other.modelHex &&
                serial == other.serial && panelUUID == other.panelUUID && isBuiltin == other.isBuiltin
        }
        // Below-camera modes must have a full-panel counterpart at the same
        // horizontal scale. A generic 16:10 mode can be inset on all four sides.
        func belowCamera(_ mode: ModeChoice) -> Bool {
            guard isBuiltin, mode.safe, !mode.matchesNativeAspect,
                  mode.width * 10 == mode.height * 16,
                  mode.pixelWidth * 10 == mode.pixelHeight * 16,
                  native.width * 10 < native.height * 16 else { return false }
            return choices.contains { full in
                full.safe && full.matchesNativeAspect && full.width == mode.width &&
                full.pixelWidth == mode.pixelWidth && full.milliHz == mode.milliHz &&
                full.height > mode.height && full.pixelHeight > mode.pixelHeight
            }
        }

        var cameraBand: Bool { reference != .unconfirmed && choices.contains(where:belowCamera) }
        func selectableModes(includeInset: Bool = false, includeOtherRatios: Bool = false) -> [ModeChoice] {
            let allowInset = includeInset && cameraBand
            return choices.filter { mode in
                guard mode.safe, mode.isHiDPI || mode.pixels == mode.size else { return false }
                if reference == .unconfirmed || mode.matchesNativeAspect || (!isBuiltin && includeOtherRatios) { return true }
                return allowInset && mode.width * 10 == mode.height * 16
            }
        }

        func resolutionRows(hiDPI: Bool, notch: Bool, includeSystem: Bool = true,
                            includeInset: Bool = true, includeOtherRatios: Bool = false) -> [ResolutionRow] {
            let widescreen = Size(16, 10)
            let allowInset = notch && includeInset && isBuiltin &&
                native.width * 10 < native.height * 16 && !native.matches(widescreen)
            func priority(_ mode: ModeChoice) -> Int {
                if mode == current { return 2 }
                return mode.milliHz == current?.milliHz ? 1 : 0
            }
            var rows: [Size: ResolutionRow] = [:]
            if includeSystem || allowInset {
                for mode in selectableModes(includeInset: allowInset, includeOtherRatios: includeSystem && includeOtherRatios) where mode.isHiDPI == hiDPI {
                    guard includeSystem || !mode.matchesNativeAspect else { continue }
                    let size = mode.size
                    if let previous = rows[size]?.choice, priority(previous) >= priority(mode) { continue }
                    rows[size] = ResolutionRow(size: size, choice: mode, inset: allowInset && !mode.matchesNativeAspect, hiDPI:hiDPI)
                }
            }
            return rows.values.sorted {
                ($0.size.width, $0.size.height) > ($1.size.width, $1.size.height)
            }
        }

        func visible(otherRatios: Bool, rates: Bool) -> [ModeChoice] {
            var seen = Set<String>()
            return choices.filter {
                (otherRatios || $0.matchesNativeAspect || $0.id == current?.id || $0.isNative)
                    && (rates || seen.insert($0.group).inserted)
            }
        }
    }

    // EDID's preferred timing is a geometry hint. Never create a mode from it.
    static func preferredTiming(_ data: Data, vendor: UInt32, model: UInt32) -> Size? {
        guard data.count >= 128, vendor != 0, model != 0 else { return nil }
        let b = Array(data.prefix(128))
        guard b.starts(with: [0,255,255,255,255,255,255,0]), b.reduce(UInt8(0), &+) == 0,
              UInt32(b[8]) << 8 | UInt32(b[9]) == vendor,
              UInt32(b[11]) << 8 | UInt32(b[10]) == model,
              b[18] == 1, (3...4).contains(b[19]), b[20] & 128 != 0, b[24] & 2 != 0,
              b[54] != 0 || b[55] != 0, b[71] & 128 == 0 else { return nil }
        let width = Int(b[56]) + (Int(b[58] & 0xf0) << 4)
        let height = Int(b[59]) + (Int(b[61] & 0xf0) << 4)
        return width >= 320 && height >= 200 ? Size(width,height) : nil
    }

    private typealias PanelInfo = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private static let panelInfo: PanelInfo? = {
        guard let lib = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay",RTLD_LAZY) else { return nil }
        guard let fn = dlsym(lib,"CoreDisplay_DisplayCreateInfoDictionary") else {
            dlclose(lib)
            return nil
        }
        return unsafeBitCast(fn,to:PanelInfo.self)
    }()

    static func preferredTiming(on id: CGDirectDisplayID, includeBuiltin: Bool = false) -> Size? {
        guard includeBuiltin || CGDisplayIsBuiltin(id) == 0,
              let info = panelInfo?(id)?.takeRetainedValue() as? [String:Any],
              info["kCGDisplayIsVirtualDevice"] as? Bool != true,
              info["kCGDisplayIsAirPlay"] as? Bool != true,
              (info["kCGDisplayID"] as? NSNumber)?.uint32Value == id,
              let bytes = (info["IODisplayEDIDOriginal"] ?? info["IODisplayEDID"]) as? Data
        else { return nil }
        return preferredTiming(bytes, vendor:CGDisplayVendorNumber(id), model:CGDisplayModelNumber(id))
    }

    // Session display IDs and EDID serials are never preference keys.
    static func panelKey(_ screen: ScreenListing, in screens: [ScreenListing]) -> String? {
        // A failed EDID read can still produce a UUID for a generic display.
        guard !screen.missingModel, let uuid = screen.panelUUID, uuid.uuidString != "00000000-0000-0000-0000-000000000000",
              screens.filter({ $0.id == screen.id }).count == 1,
              screens.filter({ $0.panelUUID == uuid }).count == 1,
              screens.contains(where: { $0.samePanel(as:screen) }) else { return nil }
        return "\(uuid.uuidString).\(screen.vendorHex).\(screen.modelHex)"
    }

    static func modeChoice(_ m: Record, on d: CGDirectDisplayID, native: Size, reference: Reference) -> ModeChoice {
        ModeChoice(displayID: d, modeID: m.mode, size: m.size, pixels: m.pixels, milliHz: m.milliHz,
                   isNative: reference == .native && m.size == native && m.pixels == native,
                   isExtended: reference != .unconfirmed && m.size.larger(than: native), matchesNativeAspect: m.size.matches(native),
                   safe: m.safe)
    }

    // Some drivers return an active non-GUI variant alongside a selectable
    // twin. Only the GUI bit may differ. Never substitute a nearby timing.
    static func activeRecord(_ current: Record, in records: [Record]) -> Record {
        guard !current.safe else { return current }
        return records.first {
            $0.safe && $0.mode == current.mode && $0.flags == current.flags &&
            $0.size == current.size && $0.pixels == current.pixels && $0.milliHz == current.milliHz
        } ?? current
    }

    static func catalog(_ d: CGDirectDisplayID, current mode: Record?, records: [Record],
                        builtin: Bool = false, mirrored: Bool = false, source: CGDirectDisplayID = 0,
                        vendor: UInt32 = 0, model: UInt32 = 0, serial: UInt32 = 0, hidden: [Size] = [],
                        role observed: Role? = nil, preferred: Size? = nil, panelUUID: UUID? = nil) -> ScreenListing {
        let role = observed ?? (source != 0 && source != d ? .follower : mirrored ? .source : .independent)
        guard let active = mode else {
            return ScreenListing(displayID:d,vendorHex:String(vendor,radix:16),modelHex:String(model,radix:16),
                                 serial:serial,panelUUID:panelUUID,isBuiltin:builtin,mirrored:mirrored,mirrorSource:source,
                                 native:Size(0,0),standard:Size(0,0),reference:.unconfirmed,current:nil,role:role,
                                 choices:[],canReselectCurrent:false,restricted:[])
        }
        let cur = activeRecord(active, in:records)
        let usable = records.filter { $0.usable && $0.size.area > 0 && $0.pixels.area > 0 }
        let safe = usable.filter(\.safe)
        let nativeRecords = safe.filter { $0.flags & 0x0200_0000 != 0 }
        let defaults = safe.filter { $0.flags & 4 != 0 }
        let reference: Reference
        let native: Size
        let markedDefaults = nativeRecords.filter { $0.flags & 4 != 0 }
        if let marked = nativeRecords.first(where: { $0.pixels == preferred })
            ?? (Set(markedDefaults.map(\.pixels)).count == 1 ? markedDefaults.first : nil)
            ?? (Set(nativeRecords.map(\.pixels)).count == 1 ? nativeRecords.first : nil) {
            native = marked.pixels
            reference = .native
        } else if let preferred, safe.contains(where: { $0.pixels == preferred }) {
            native = preferred
            reference = .preferred
        } else if let mode = defaults.first, Set(defaults.map(\.pixels)).count == 1 {
            native = mode.pixels
            reference = .systemDefault
        } else {
            native = cur.size
            reference = .unconfirmed
        }
        let standard = defaults.first { $0.pixels == native && $0.pixels != $0.size }?.size
            ?? defaults.first { $0.pixels == native }?.size ?? native
        func choice(_ m: Record) -> ModeChoice {
            modeChoice(m, on:d, native:native, reference:reference)
        }
        let current = choice(cur)
        var seen = Set<String>()
        let sorted = ([cur] + usable.filter(\.safe) + usable).map(choice).filter { seen.insert($0.id).inserted }.sorted {
            if $0.size.area != $1.size.area { return $0.size.area > $1.size.area }
            if $0.group != $1.group { return $0.group < $1.group }
            if ($0.id == current.id) != ($1.id == current.id) { return $0.id == current.id }
            if ($0.milliHz == current.milliHz) != ($1.milliHz == current.milliHz) { return $0.milliHz == current.milliHz }
            return $0.milliHz > $1.milliHz
        }
        let restricted = Set(hidden).subtracting(sorted.map(\.size)).filter {
            $0.matches(native) && $0.larger(than: native)
        }.sorted { $0.area < $1.area }
        return ScreenListing(displayID: d, vendorHex: String(vendor,radix:16), modelHex: String(model,radix:16),
                             serial: serial, panelUUID: panelUUID, isBuiltin: builtin, mirrored: mirrored, mirrorSource: source, native: native,
                             standard: standard, reference:reference, current: current, role: role, choices: sorted,
                             canReselectCurrent: current.safe && usable.contains { $0.safe && $0.mode == cur.mode && current.matches($0) },
                             restricted: restricted)
    }

    // SkyLight indexes are ephemeral. Resolve a fresh index from the CG
    // mode identity and complete geometry immediately before configuration.
    struct HiddenMode {
        let index, bits: UInt32
        let record: Record

        // Once selected, CG publishes the active 2× alias as non-GUI.
        // It must not shadow the validated slot on keep or rollback.
        func canUseSlot(over matches: [Record]) -> Bool {
            matches.isEmpty || (record.pairedBacking &&
                matches.allSatisfy { !$0.usable && $0.flags == record.flags })
        }

        init?(_ fields: [UInt32], index: UInt32, backingModes: [Record] = []) {
            guard fields.count == 53, fields[0] == index,
                  (320...16384).contains(fields[2]), (200...16384).contains(fields[3]),
                  fields[49] != 0, fields[47] > 0,
                  fields[7] == 8 || fields[7] == 10 else { return nil }
            let scale = Float(bitPattern:fields[52])
            guard scale == 1 || scale == 2, fields[50] == fields[2] * UInt32(scale),
                  fields[51] == fields[3] * UInt32(scale) else { return nil }
            let size = Size(Int(fields[2]),Int(fields[3]))
            let pixels = Size(Int(fields[50]),Int(fields[51]))
            var mode = Record(size,pixels,Double(fields[47])/65536,fields[48],Int32(bitPattern:fields[49]))
            // Sequoia on Intel can clear the valid bit only on the 2× alias.
            // Require its exact valid 1× backing, never just a matching size.
            if fields[1] & 1 == 0 || !mode.safe {
                guard scale == 2, fields[7] == 8, fields[46] == 212,
                      pixels.width <= 5120, pixels.height <= 2880,
                      mode.flags == 0x0060_0002 || mode.flags == 0x0020_0002,
                      fields[1] == (0x4000_0000 | (mode.flags & ~2)),
                      backingModes.contains(where: {
                          $0.safe && $0.mode == mode.mode && $0.milliHz == mode.milliHz &&
                          $0.size == pixels && $0.pixels == pixels && $0.flags == (mode.flags | 1)
                      }) else { return nil }
                mode.pairedBacking = true
            }
            guard mode.safe, mode.milliHz > 0 else { return nil }
            self.index = index
            bits = fields[7]
            record = mode
        }
    }

    static func missingModes(_ modes: [HiddenMode], publicRecords: [Record]) -> [HiddenMode] {
        // Intel exposes the same I/O timing ID for 3840×2400 at 1× and
        // 1920×1200 at 2×. Only the SkyLight index distinguishes these modes.
        let published = Dictionary(grouping:publicRecords,by:\.mode)
        var result = [HiddenMode]()
        for (id, group) in Dictionary(grouping:modes,by:{ $0.record.mode }) {
            guard let timing = group.first?.record else { continue }
            let known = published[id] ?? []
            guard (known + group.map(\.record)).allSatisfy({
                $0.pixels == timing.pixels && $0.milliHz == timing.milliHz
            }) else { continue }
            for (size, variants) in Dictionary(grouping:group,by:{ $0.record.size }) {
                guard let chosen = variants.min(by:{ ($0.bits,$0.index) < ($1.bits,$1.index) }) else { continue }
                guard chosen.canUseSlot(over:known.filter { $0.size == size }) else { continue }
                result.append(chosen)
            }
        }
        return result.sorted { $0.index < $1.index }
    }

    private typealias Count = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias Read = @convention(c) (UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
    private typealias Configure = @convention(c) (CGDisplayConfigRef, UInt32, UInt32) -> Int32
    // Keep the library loaded for the lifetime of these function pointers.
    private static let skyLight: (count: Count, read: Read, configure: Configure)? = {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",RTLD_LAZY) else { return nil }
        guard let count = dlsym(lib,"CGSGetNumberOfDisplayModes"),
              let read = dlsym(lib,"CGSGetDisplayModeDescriptionOfLength"),
              let configure = dlsym(lib,"CGSConfigureDisplayMode") else {
            dlclose(lib)
            return nil
        }
        return (unsafeBitCast(count,to:Count.self), unsafeBitCast(read,to:Read.self),
                unsafeBitCast(configure,to:Configure.self))
    }()

    private static func hiddenModes(_ output: Output, in outputs: [Output], publicRecords: [Record]) -> [HiddenMode] {
        let id = output.id
        let dimensions = CGDisplayScreenSize(id)
        guard output.role(in:outputs) == .independent, output.mode != nil,
              CGDisplayVendorNumber(id) != 0, CGDisplayModelNumber(id) != 0,
              dimensions.width > 0, dimensions.height > 0,
              publicRecords.contains(where: { $0.safe && $0.flags & 0x0200_0004 != 0 }) || preferredTiming(on:id) != nil,
              let skyLight else { return [] }
        var n: UInt32 = 0
        guard skyLight.count(id,&n) == 0, n <= 2048 else { return [] }
        var modes = [HiddenMode]()
        var aliases = [(UInt32,[UInt32])]()
        for i in 0..<n {
            var fields = [UInt32](repeating: 0, count: 53)
            let status = fields.withUnsafeMutableBytes { skyLight.read(id,i,$0.baseAddress!,212) }
            guard status == 0 else { continue }
            if let mode = HiddenMode(fields,index:i) {
                modes.append(mode)
            } else if fields[52] == Float(2).bitPattern && fields[7] == 8 {
                aliases.append((i,fields))
            }
        }
        #if arch(x86_64)
        if !aliases.isEmpty, CGDisplayIsBuiltin(id) != 0, CGDisplayVendorNumber(id) != 0x610,
           let panel = preferredTiming(on:id,includeBuiltin:true),
           publicRecords.contains(where: {
               $0.safe && $0.flags & 0x0200_0000 != 0 && $0.pixels == panel && $0.size == panel
           }) {
            // Both aliases can be missing from CoreGraphics. Validate the
            // same-depth backing independently before resolving any 2× alias.
            let backing = modes.filter { $0.bits == 8 }.map(\.record)
            modes += aliases.compactMap { HiddenMode($0.1,index:$0.0,backingModes:backing) }
        }
        #endif
        return missingModes(modes,publicRecords:publicRecords)
    }

    // LANDesktop.mm owns this display for one accepted stream. It must never
    // enter a physical preset, the resolution picker or a brightness route.
    static func isLANDesktop(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == 0x5845 && CGDisplayModelNumber(id) == 3
    }

    static func listScreens() -> [ScreenListing] { inventory().map(\.screen) }

    // Layout snapshots need every timing, including duplicates hidden by the picker.
    static func inventory() -> [(screen: ScreenListing, records: [Record])] {
        guard let outputs = online() else { return [] }
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return outputs.filter { !isLANDesktop($0.id) }.map { output in
            let d = output.id
            let all = output.mode == nil ? [] : (CGDisplayCopyAllDisplayModes(d,opts) as? [CGDisplayMode] ?? [])
            let records = all.map(Record.init)
            let extra = hiddenModes(output,in:outputs,publicRecords:records)
            let uuid = CGDisplayCreateUUIDFromDisplayID(d).flatMap {
                UUID(uuidString:CFUUIDCreateString(nil,$0.takeRetainedValue()) as String)
            }
            let available = records + extra.map(\.record)
            let screen = catalog(d,current:output.mode,records:available,
                           builtin:CGDisplayIsBuiltin(d) != 0,mirrored:output.mirrored,
                           source:output.source,vendor:CGDisplayVendorNumber(d),
                           model:CGDisplayModelNumber(d),serial:CGDisplaySerialNumber(d),
                           role:output.role(in:outputs),preferred:output.mode == nil ? nil : preferredTiming(on:d),panelUUID:uuid)
            return (screen:screen, records:available)
        }.sorted { !$0.screen.follows && $1.screen.follows }
    }

    enum SwitchError: LocalizedError, Sendable {
        case modeNotFound
        case beginFailed(CGError)
        case configureFailed(CGError)
        case completeFailed(CGError)

        var errorDescription: String? {
            switch self {
            case .modeNotFound: return "Requested display mode is not available on this display."
            case .beginFailed(let e): return "CGBeginDisplayConfiguration failed (\(e.rawValue))."
            case .configureFailed(let e): return "CGConfigureDisplayWithDisplayMode failed (\(e.rawValue))."
            case .completeFailed(let e): return "CGCompleteDisplayConfiguration failed (\(e.rawValue))."
            }
        }
    }

    static func physical(_ output: Output, in outputs: [Output]) -> Bool {
        let id = output.id
        let dimensions = CGDisplayScreenSize(id)
        guard output.role(in:outputs) == .independent,
              CGDisplayVendorNumber(id) != 0, CGDisplayModelNumber(id) != 0,
              dimensions.width > 0, dimensions.height > 0,
              let info = panelInfo?(id)?.takeRetainedValue() as? [String:Any],
              (info["kCGDisplayID"] as? NSNumber)?.uint32Value == id,
              info["kCGDisplayIsVirtualDevice"] as? Bool != true,
              info["kCGDisplayIsAirPlay"] as? Bool != true else { return false }
        if CGDisplayIsBuiltin(id) != 0 || info["IODisplayEDIDOriginal"] is Data ||
            info["IODisplayEDID"] is Data { return true }
        #if arch(arm64) && XE_GUI
        // CoreDisplay may omit EDID over USB-C. Require a unique physical DCP
        // connector with matching vendor, product and serial from IORegistry.
        return VolumeDisplay.current(id)?.connector != nil
        #else
        return false
        #endif
    }

    static func canRestorePair(_ screens: [ScreenListing]) -> Bool {
        guard screens.count == 2, screens[0].id != screens[1].id,
              let outputs = online(), outputs.count == 2 else { return false }
        return screens.allSatisfy { screen in
            screen.canReselectCurrent && screen.role == .independent &&
            outputs.contains { $0.id == screen.id && $0.mode != nil && physical($0,in:outputs) }
        }
    }

    static func apply(displayID: CGDirectDisplayID, choice: ModeChoice, permanent: Bool) -> Result<Void, SwitchError> {
        guard displayID == choice.displayID, !isLANDesktop(displayID), let outputs = online(),
              let output = outputs.first(where: { $0.id == displayID }), output.mode != nil,
              [.source, .independent].contains(output.role(in:outputs)) else {
            return .failure(.modeNotFound)
        }
        var targets = [choice]
        if outputs.count > 1, physical(output,in:outputs) {
            for peer in outputs where peer.id != displayID && physical(peer,in:outputs) {
                guard let mode = peer.mode else { return .failure(.modeNotFound) }
                let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
                var variants = [Record]()
                if !mode.safe {
                    variants = (CGDisplayCopyAllDisplayModes(peer.id,options) as? [CGDisplayMode] ?? []).map(Record.init)
                    variants += hiddenModes(peer,in:outputs,publicRecords:variants).map(\.record)
                }
                guard let current = catalog(peer.id,current:mode,records:variants).current else {
                    return .failure(.modeNotFound)
                }
                targets.append(current)
            }
        }
        // An app-only preview can undo a later permanent Keep when this process
        // exits. Preview in the login session and explicitly undo unconfirmed changes.
        return configure(targets,outputs:outputs,option:permanent ? .permanently : .forSession)
    }

    static func applyPair(_ screens: [ScreenListing], permanent: Bool) -> Result<Void, SwitchError> {
        let live = listScreens()
        guard canRestorePair(screens), screens.allSatisfy({ panelKey($0,in:live) != nil }),
              let outputs = online(), outputs.count == 2,
              outputs.allSatisfy({ physical($0,in:outputs) }) else { return .failure(.modeNotFound) }
        let targets = screens.compactMap(\.current)
        guard targets.map(\.displayID) == screens.map(\.id) else { return .failure(.modeNotFound) }
        // Closing a process with an app-only restore reverts both outputs to the
        // saved configuration. Restore the captured pair for this login only.
        return configure(targets,outputs:outputs,option:permanent ? .permanently : .forSession)
    }

    // Public IDs take precedence. Never substitute a different geometry or refresh
    // for a reused ID, or treat a CG mode ID as a SkyLight index.
    static func resolve(_ choice: ModeChoice, publicRecords: [Record], hidden: [HiddenMode]) -> (standard: Int?, index: UInt32?)? {
        guard choice.safe, choice.isHiDPI || choice.size == choice.pixels else { return nil }
        let timing = publicRecords.indices.filter { publicRecords[$0].mode == choice.modeID }
        guard timing.allSatisfy({ publicRecords[$0].pixels == choice.pixels &&
            publicRecords[$0].milliHz == choice.milliHz }) else { return nil }
        let matches = timing.filter { choice.matches(publicRecords[$0]) }
        if let first = matches.first(where:{ publicRecords[$0].safe }) {
            return (first,nil)
        }
        guard let mode = hidden.first(where: { $0.record.mode == choice.modeID && choice.matches($0.record) }),
              mode.canUseSlot(over:matches.map { publicRecords[$0] })
        else { return nil }
        return (nil,mode.index)
    }

    private static func configure(_ targets: [ModeChoice], outputs: [Output], option: CGConfigureOption) -> Result<Void, SwitchError> {
        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let config else { return .failure(.beginFailed(beginErr)) }
        if case .failure(let error) = stage(targets, outputs:outputs, in:config) {
            CGCancelDisplayConfiguration(config)
            return .failure(error)
        }
        let doneErr = CGCompleteDisplayConfiguration(config, option)
        guard doneErr == .success else { return .failure(.completeFailed(doneErr)) }
        return .success(())
    }

    // A scene stages origins in the same transaction. Resolve indexes at submission time.
    static func stage(_ targets: [ModeChoice], outputs: [Output], in config: CGDisplayConfigRef) -> Result<Void, SwitchError> {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        for choice in targets {
            let id = choice.displayID
            guard let output = outputs.first(where: { $0.id == id }) else {
                return .failure(.modeNotFound)
            }
            let modes = (CGDisplayCopyAllDisplayModes(id,opts) as? [CGDisplayMode]) ?? []
            let records = modes.map(Record.init)
            let hidden = records.contains { $0.safe && $0.mode == choice.modeID && choice.matches($0) } ? [] :
                hiddenModes(output,in:outputs,publicRecords:records)
            let error: CGError
            let match = resolve(choice,publicRecords:records,hidden:hidden)
            if let slot = match?.standard {
                error = CGConfigureDisplayWithDisplayMode(config,id,modes[slot],nil)
            } else if let index = match?.index,
                      let skyLight {
                error = CGError(rawValue:skyLight.configure(config,id,index)) ?? .failure
            } else {
                return .failure(.modeNotFound)
            }
            guard error == .success else {
                return .failure(.configureFailed(error))
            }
        }
        return .success(())
    }

    static func cliReport(_ screens: [ScreenListing] = listScreens()) -> String {
        if screens.isEmpty { return "Displays: no online display detected." }
        var lines = [String]()
        for (idx, s) in screens.enumerated() {
            let native = s.current == nil ? "mode unavailable" : s.reference.rawValue + " " + s.native.id
            lines.append("Display \(idx + 1) (\(s.vendorHex):\(s.modelHex), \(native)):")
            if s.follows { lines.append("  Mirror destination · read-only") }
            else if s.role == .unresolved { lines.append("  Inactive or unresolved mirror topology · read-only") }
            else if s.mirrored { lines.append("  Mirror source · changes affect the entire group") }
            for c in s.selectableModes() {
                let mark = c.id == s.current?.id ? "*" : " "
                let hz = c.milliHz > 0 ? "@\(c.hz)Hz" : ""
                var tags = [String]()
                if c.isNative { tags.append("native") }
                if c.isExtended { tags.append("extended +\(c.areaGainPercent(relativeTo: s.native))%") }
                if c.isHiDPI { tags.append("HiDPI") }
                let suffix = tags.isEmpty ? "" : "  [\(tags.joined(separator: ", "))]"
                lines.append("  \(mark) \(c.width)x\(c.height)\(hz) (render \(c.pixelWidth)x\(c.pixelHeight))\(suffix)")
            }
            if !s.restricted.isEmpty {
                lines.append("  Hidden by macOS (unavailable directly): " + s.restricted.map(\.id).joined(separator: ", "))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func cliSet(_ spec: String, displayIndex: Int = 1) throws -> String {
        let screens = listScreens()
        guard displayIndex >= 1, displayIndex <= screens.count else {
            throw NSError(domain: "Display index \(displayIndex) out of range (1...\(max(screens.count, 1)))", code: 2)
        }
        let screen = screens[displayIndex - 1]
        guard screen.editable else {
            throw NSError(domain:"Display is read-only. Select the active mirror source or an independent display.",code:2)
        }
        let parts = spec.lowercased().components(separatedBy: "@")
        let dims = parts[0].components(separatedBy: "x")
        let rawRate = parts.count == 2 ? parts[1] : ""
        let hz = Double(rawRate.hasSuffix("hz") ? String(rawRate.dropLast(2)) : rawRate)
        guard parts.count <= 2, dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]),
              parts.count == 1 || hz.map({ $0.isFinite && $0 >= 0.001 && $0 < 10_000 }) == true else {
            throw NSError(domain: "Usage: xecontrol resolution [list | <WIDTH>x<HEIGHT>[@HZ]]", code: 2)
        }
        let candidates = screen.selectableModes().filter { c in
            c.width == w && c.height == h && (hz.map { Int(($0 * 1000).rounded()) == c.milliHz } ?? true)
        }
        guard let best = candidates.first(where: { $0.isHiDPI }) ?? candidates.first else {
            throw NSError(domain: "Mode \(spec) is not listed for Display \(displayIndex). Run `xecontrol resolution list` first.", code: 1)
        }
        guard screen.canReselectCurrent, let original = screen.current else {
            throw NSError(domain:"Current display mode cannot be restored.",code:1)
        }
        switch apply(displayID: screen.displayID, choice: best, permanent: true) {
        case .success:
            for _ in 0..<12 {
                guard let actual = listScreens().first(where: { $0.samePanel(as: screen) }) else { break }
                if actual.current?.id == best.id && actual.current?.modeID == best.modeID {
                    return "Switched Display \(displayIndex) to \(best.width)x\(best.height)" + (best.milliHz > 0 ? "@\(best.hz)Hz" : "")
                }
                Thread.sleep(forTimeInterval:0.1)
            }
            if let actual = listScreens().first(where: { $0.samePanel(as:screen) }),
               actual.role == screen.role, actual.current?.id != original.id {
                _ = apply(displayID:screen.id, choice:original, permanent:true)
            }
            throw NSError(domain:"Could not verify the requested display mode. Check Displays settings.",code:1)
        case .failure(let err):
            throw NSError(domain: err.localizedDescription, code: 1)
        }
    }
}

func appleGPUCores() -> Int? {
    guard !XeHost.current.isIntel else { return nil }
    let entry=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AGXAccelerator"))
    guard entry != 0 else { return nil }
    defer { IOObjectRelease(entry) }
    let v=IORegistryEntryCreateCFProperty(entry,"gpu-core-count" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
    guard let n=v as? NSNumber, n.intValue>0 else { return nil }
    return n.intValue
}

enum MacFieldUSB {
    // IOServiceMatching includes subclasses (e.g. vendor-specific XHCI drivers).
    // Keep handles local and discard partial results if hotplug invalidated a walk.
    private static func collect<T>(_ iterator: io_iterator_t, _ read: (io_object_t) -> T) -> [T]? {
        guard iterator != IO_OBJECT_NULL else { return [] }
        defer { IOObjectRelease(iterator) }
        var values = [T]()
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            values.append(read(entry))
        }
        return IOIteratorIsValid(iterator) != 0 ? values : nil
    }

    private static func services<T>(_ name: String, _ read: (io_service_t) -> T) -> [T]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS
        else { return nil }
        return collect(iterator, read)
    }

    private static func rootPorts(_ controller: io_service_t) -> Int? {
        // Only direct IOService children count. Hub ports and the injected "ports"
        // property are not root services. HS and SS can share one physical socket.
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(controller, kIOServicePlane, &iterator) == KERN_SUCCESS
        else { return nil }
        return collect(iterator) { IOObjectConformsTo($0, "AppleUSBHostPort") != 0 }?.filter { $0 }.count
    }

    static func interfaceClass(_ value: Any?) -> UInt8? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return UInt8(exactly: number)
    }

    static func counts(ports: [Int?]?, devices: Int?, interfaces: [UInt8?]?) -> [String:Int] {
        var result = [String:Int]()
        result["usbControllers"] = ports?.count
        if let ports, !ports.contains(nil), let peak = ports.compactMap({ $0 }).max() {
            result["usbHostPorts"] = ports.compactMap { $0 }.reduce(0, +)
            result["usbMaxPortsPerController"] = peak
        }
        result["usbDevices"] = devices
        if let interfaces, !interfaces.contains(nil) {
            result["usbHIDInterfaces"] = interfaces.filter { $0 == 3 }.count
        }
        return result
    }

    static func snapshot() -> [String:Int] {
        let ports = services("AppleUSBHostController", rootPorts)
        let devices = services("IOUSBHostDevice") { _ in () }?.count
        let interfaces = services("IOUSBHostInterface") { entry in
            interfaceClass(IORegistryEntryCreateCFProperty(entry, "bInterfaceClass" as CFString,
                                                           kCFAllocatorDefault, 0)?.takeRetainedValue())
        }
        return counts(ports: ports, devices: devices, interfaces: interfaces)
    }
}
