import Foundation
import CoreGraphics
import Darwin

// This is also the CLI export schema. Keep identifiers, device names, paths
// and arbitrary tool output out of it, including on partial failures.
struct ScreenMode: Codable, Equatable, Sendable {
    let width, height, pixelWidth, pixelHeight: Int?
    let hertz: Double?
    let mirrored, main: Bool

    let role: DisplayResolution.Role
    var highDensity: Bool? {
        guard let width, let height, let pixelWidth, let pixelHeight else { return nil }
        return Self.highDensity(width,height,pixelWidth,pixelHeight)
    }
    static func highDensity(_ width:Int, _ height:Int, _ pixels:Int, _ lines:Int) -> Bool? {
        guard min(width,height,pixels,lines) > 0 else { return nil }
        if width == pixels && height == lines { return false }
        guard pixels > width, lines > height else { return nil }
        return true
    }
    static func capture() -> [Self]? {
        DisplayResolution.online().map(summary)
    }
    static func summary(_ outputs:[DisplayResolution.Output]) -> [Self] {
        outputs.map { output in
            let mode = output.mode
            let rate = mode?.milliHz ?? 0
            return Self(width:mode?.size.width,height:mode?.size.height,
                        pixelWidth:mode?.pixels.width,pixelHeight:mode?.pixels.height,
                        hertz:rate > 0 ? Double(rate)/1000 : nil,
                        mirrored:output.mirrored || output.source != 0,
                        main:output.main,role:output.role(in:outputs))
        }.sorted { $0.sortKey < $1.sortKey }
    }
    private var sortKey:String {
        "\(main ? 0 : 1)-\(role.rawValue)-\(width ?? 0)-\(height ?? 0)-\(pixelWidth ?? 0)-\(pixelHeight ?? 0)-\(hertz ?? 0)-\(mirrored)"
    }
}

struct BootVolume: Codable, Equatable, Sendable {
    let bus: String?
    let ssd: Bool?
    let total, free: UInt64?
    static func parse(_ d:[String:Any]) -> Self? {
        let bus = (d["BusProtocol"] as? String).flatMap { ["SATA","PCI-Express","USB","Apple Fabric","NVMe","Thunderbolt"].contains($0) ? $0 : nil }
        let ssd = d["SolidState"] as? Bool
        func amount(_ key:String) -> UInt64? {
            guard let v = (d[key] as? NSNumber)?.int64Value, v >= 0 else { return nil }
            return UInt64(v)
        }
        // Data volume FreeSpace may be zero even with ample container space.
        let apfs = (d["FilesystemType"] as? String)?.lowercased() == "apfs"
        let total = amount(apfs ? "APFSContainerSize" : "TotalSize")
        let free = amount(apfs ? "APFSContainerFree" : "FreeSpace")
        guard bus != nil || ssd != nil || total != nil else { return nil }
        let valid = total.map { $0 > 0 && (free ?? 0) <= $0 } == true
        return Self(bus:bus,ssd:ssd,total:valid ? total : nil,free:valid ? free : nil)
    }
    static func read() -> Self? {
        let xml = runTool("/usr/sbin/diskutil",["info","-plist","/System/Volumes/Data"],requireSuccess:true)
        guard let d = try? PropertyListSerialization.propertyList(from:Data(xml.utf8),format:nil) as? [String:Any] else { return nil }
        return parse(d)
    }
}

struct SleepCounts: Codable, Sendable {
    let sleep, darkWake, userWake: Int
    static func parse(_ output:String) -> Self? {
        var seen = [String:Int]()
        let labels = ["Sleep Count","Dark Wake Count","User Wake Count"]
        for line in output.components(separatedBy:.newlines) {
            let fields = line.components(separatedBy:":").map { $0.trimmingCharacters(in:.whitespaces) }
            guard fields.count == 2, labels.contains(fields[0]) else { continue }
            guard seen[fields[0]] == nil, let n = Int(fields[1]), n >= 0 else { return nil }
            seen[fields[0]] = n
        }
        guard let s = seen[labels[0]],let d = seen[labels[1]],let u = seen[labels[2]] else { return nil }
        return Self(sleep:s,darkWake:d,userWake:u)
    }
}

struct DeviceCheck: Codable, Sendable {
    let captured: Date
    let volume: BootVolume?
    let displays: [ScreenMode]?
    let boot: SleepCounts?
    static func capture() -> Self {
        let s = SleepCounts.parse(runTool("/usr/bin/pmset",["-g","stats"],requireSuccess:true))
        let disk = BootVolume.read()
        return Self(captured:Date(),volume:disk,displays:ScreenMode.capture(),boot:s)
    }
}

func deviceJSON<T:Encodable>(_ value:T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys,.prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding:try encoder.encode(value),as:UTF8.self)
}

struct StorageReadback: Codable, Sendable {
    let bytes: Int
    let writeSyncMS, readMS: Double
    let finished: Date
    enum Failure: String, LocalizedError {
        case location, space, creation, cleanup, cache, write, sync, read, mismatch
        var errorDescription:String? { "Storage verification failed (\(rawValue))." }
    }
    static func run() throws -> Self {
        let folder = FileManager.default.temporaryDirectory
        var src = stat(), dst = stat()
        guard stat("/System/Volumes/Data",&src) == 0, stat(folder.path,&dst) == 0,
              src.st_dev == dst.st_dev else { throw Failure.location }
        guard let space = try? folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
              space > 512 * 1024 * 1024 else { throw Failure.space }
        var path = Array(folder.appendingPathComponent("xe-verify.XXXXXX").path.utf8CString)
        let fd = mkstemp(&path)
        guard fd >= 0 else { throw Failure.creation }
        defer { Darwin.close(fd) }
        // Remove the directory entry before allocating any blocks, even on cancellation.
        guard unlink(path) == 0 else { throw Failure.cleanup }
        guard fcntl(fd,F_NOCACHE,1) == 0 else { throw Failure.cache }
        let count = 16 * 1024 * 1024
        var expected = Data(count:count)
        expected.withUnsafeMutableBytes { (p:UnsafeMutableRawBufferPointer) in arc4random_buf(p.baseAddress!,count) }
        var actual = Data(count:count)
        func transfer(_ writing:Bool, _ ptr:UnsafeMutableRawPointer) throws {
            var pos = 0
            while pos < count {
                try Task.checkCancellation()
                let size = min(1024*1024,count-pos)
                let done = writing ? pwrite(fd,ptr+pos,size,off_t(pos)) : pread(fd,ptr+pos,size,off_t(pos))
                if done < 0 && errno == EINTR { continue }
                guard done > 0 else { throw writing ? Failure.write : Failure.read }
                pos += done
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        try expected.withUnsafeMutableBytes { (p:UnsafeMutableRawBufferPointer) in try transfer(true,p.baseAddress!) }
        guard fsync(fd) == 0 else { throw Failure.sync }
        let mid = DispatchTime.now().uptimeNanoseconds
        try actual.withUnsafeMutableBytes { (p:UnsafeMutableRawBufferPointer) in try transfer(false,p.baseAddress!) }
        let end = DispatchTime.now().uptimeNanoseconds
        guard actual == expected else { throw Failure.mismatch }
        return Self(bytes:count,writeSyncMS:Double(mid-start)/1e6,readMS:Double(end-mid)/1e6,finished:Date())
    }
}
