import Foundation
import CoreGraphics
import Metal
import IOKit
import Darwin

enum XeHost: Sendable, Equatable {
    case intel, apple, translated

    static let current: XeHost = {
        #if arch(arm64)
        return .apple
        #else
        // Rosetta presents an x86_64 process. Both sysctls return binary integers.
        func flag(_ name: String) -> Bool {
            var value: Int32 = 0
            var size = MemoryLayout.size(ofValue: value)
            return sysctlbyname(name, &value, &size, nil, 0) == 0 && size == 4 && value == 1
        }
        return flag("sysctl.proc_translated") || flag("hw.optional.arm64") ? .translated : .intel
        #endif
    }()

    var isIntel: Bool { self == .intel }
    var label: String {
        switch self {
        case .intel: "Intel x86_64"
        case .apple: "Apple silicon · arm64"
        case .translated: "Apple silicon · Rosetta x86_64"
        }
    }
}

enum Lang: String, CaseIterable {
    case zh = "中文"
    case en = "EN"
    static var systemDefault: Lang {
        (Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true) ? .zh : .en
    }
    func t(_ zh: String, _ en: String) -> String { self == .zh ? zh : en }
}

struct SiliconSnapshot: Sendable {
    let date: Date
    let cpu, gpu, version: String
    let ram: Int
    let working: Int?
    let metal3: Bool?
    let firmware: Bool?
    let scheduled: Bool?
    let limit: Int?
    let trim: [TrimReading]
    let awdl: Bool?
    let sensors: String
    var budgetReading: BudgetReading? = nil
    var graphics: GraphicsMemory? = nil
    var legacyArchive = false
    var metal4 = false
    var gpuCores:Int? = nil
    var systemPower: PowerSetting? = nil

    static func legacyMarker(in data:Data) -> Bool {
        ["M3BA","XeMetal3BinaryArchive","newBinaryArchiveWithDescriptor:error:"].allSatisfy {
            data.range(of:Data($0.utf8)) != nil
        }
    }
    static func legacyArchiveOnDisk() -> Bool {
        guard hasTGLDriver() else { return false }
        let file = URL(fileURLWithPath:"/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib")
        guard let bytes = try? Data(contentsOf:file,options:.mappedIfSafe) else { return false }
        return legacyMarker(in:bytes)
    }

    static func firmwareReady() -> Bool? {
        guard XeHost.current.isIntel else { return nil }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let probe = property("TGLHuCProbe") as? Data
        return probe.flatMap { bytes -> Bool? in
            guard bytes.count >= 68 else { return nil }
            func word(_ i: Int) -> UInt32 {
                bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian }
            }
            return (word(12) >> 8) & 255 == 240 && word(13) == 0xF0000000 &&
                word(14) == 0xF0000000 && word(15) & 1 == 1
        }
    }

    static func capture() -> Self {
        let intel = XeHost.current.isIntel
        let drives = TrimReading.read()
        let props = gpuProperties()
        let interface = awdlState()
        let device = MTLCreateSystemDefaultDevice()
        let hasMetal4 = device.flatMap { d in MTLGPUFamily(rawValue: 5002).map { d.supportsFamily($0) } } ?? false
        return Self(date: Date(), cpu: sys("machdep.cpu.brand_string"), gpu: gpuLabel(device?.name, properties: props),
                    version: sys("kern.osproductversion"), ram: Int(ProcessInfo.processInfo.physicalMemory >> 30),
                    working: device.map { Int($0.recommendedMaxWorkingSetSize >> 20) },
                    metal3: device?.supportsFamily(.metal3), firmware: firmwareReady(),
                    scheduled: (props["XeHFISchedActive"] as? NSNumber)?.boolValue,
                    limit: kernelPowerLimitW(), trim: drives,
                    awdl: interface == "Unavailable" ? nil : interface == "UP  RUNNING",
                    sensors: intel ? String(cString: xeSMCSensors()) : "",
                    budgetReading: intel ? BudgetReading.capture() : nil, graphics: .read(),
                    legacyArchive: legacyArchiveOnDisk(), metal4: hasMetal4, gpuCores: appleGPUCores(),
                    systemPower: intel ? nil : PowerSetting.read())
    }
}

struct GPUHistory: Sendable, Equatable {
    static var holdFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/XeControl/media.hold")
    }
    static let machineHold = URL(fileURLWithPath: "/Library/Application Support/XeControl/media.hold")

    // File contents are irrelevant. Only ENOENT establishes absence. A dangling
    // marker or an inaccessible location must not authorize a benchmark.
    static func hasHold(at locations: [URL] = [holdFile, machineHold]) -> Bool {
        locations.contains { url in
            var info = stat()
            return lstat(url.path, &info) == 0 || errno != ENOENT
        }
    }

    let hold: Bool
    // Keep this conservative count compatible with historical checkups. Birth
    // and last write are file timestamps, never authority for the incident time.
    let day: Int
    let hour: Int
    let latestMinutes: Int?
    let createdDay: Int
    let createdHour: Int
    let createdWeek: Int
    // Display only. Keep the rolling hold independent of reboot and never
    // treat a modification to an older file as a new incident.
    let createdSinceBoot: Int?
    private static func bootTime() -> Date? {
        var tv = timeval()
        var n = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &n, nil, 0) == 0,
              n == MemoryLayout<timeval>.size, (0..<1_000_000).contains(tv.tv_usec) else { return nil }
        return Date(timeIntervalSince1970:Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }
    let buckets: [Int] // Created in 0–1, 1–6, 6–24, 24–72 and 72–168 hours.
    var rewrittenDay: Int { day - createdDay }
    var blocked: Bool { hold || day > 0 }
    var recheckMinutes:Int? { latestMinutes.map { 1441 - $0 } }

    func recovery(_ l:Lang) -> String {
        let next = recheckMinutes.map { m in
            l.t("若报告不再变化，约 \(m/60) 小时 \(m%60) 分钟后重新体检。","If reports stay unchanged, check again in about \(m/60) h \(m%60) min. ")
        } ?? ""
        return next + (hold ? Self.holdAdvice(l) : "")
    }

    static func holdAdvice(_ l:Lang) -> String {
        l.t("视频硬件测试（VCS0）已暂停，等待不会解除保护。保留报告，确认能现场恢复后请维护者复核停测标记、驱动和固件。",
            "Hardware video tests (VCS0) remain on hold even after waiting. Keep reports. Arrange local recovery and have the maintainer review the marker, driver and firmware.")
    }

    func recentSummary(_ l: Lang) -> String {
        let since = createdSinceBoot.map { count in
            l.t("本次启动以来新建 \(count) 份 GPU 报告。","\(count) GPU reports created since startup. ")
        } ?? ""
        guard let m=latestMinutes else {
            return since + l.t("近 24 小时未发现新建或更新的 GPU 报告。","No GPU reports created or updated in 24h.")
        }
        let age = m < 1 ? l.t("不到 1 分钟","under 1 min") : l.t("约 \(m) 分钟","~\(m) min")
        let summary = l.t("24 小时内新建 \(createdDay) 份，旧报告更新 \(rewrittenDay) 份。最近的文件变动距今\(age)。",
                          "In 24h, \(createdDay) created and \(rewrittenDay) older reports updated. Latest file change \(age) ago.")
        return since + summary + (rewrittenDay == 0 ? "" : l.t("旧报告更新不代表再次重启。"," Updates alone do not establish another reset."))
    }
    func timeline(_ l:Lang) -> String {
        l.t("现有报告按创建时间统计。1 小时内 \(createdHour) 份，24 小时内 \(createdDay) 份，7 天内 \(createdWeek) 份。文件时间可能与故障时间不同。保护按创建和修改中较晚的时间计算。",
            "Reports still on disk by creation time. \(createdHour) in 1h, \(createdDay) in 24h, \(createdWeek) in 7 days. File time may differ from the reset. Protection uses the later of creation and modification.")
    }
    // The CLI is a snapshot, never a persistent record or an authorization.
    struct Observation: Encodable {
        let status:String
        let creation1h,creation24h,creation7d,olderUpdates24h,guardedFiles24h,latestChangeMinutes:Int?
        let hold,paused:Bool
        init(_ value:GPUHistory?,fallback:()->Bool) {
            status = value == nil ? "unavailable" : "metadata"
            creation1h=value?.createdHour
            creation24h=value?.createdDay
            creation7d=value?.createdWeek
            olderUpdates24h=value?.rewrittenDay
            guardedFiles24h=value?.day
            latestChangeMinutes=value?.latestMinutes
            hold=value?.hold ?? fallback()
            paused=value?.blocked ?? true
        }
    }

    init(dates: [Date], now: Date, hold: Bool = false) {
        self.init(files:dates.filter { $0<=now }.map { ($0,$0) },now:now,hold:hold)
    }
    private init(files:[(Date,Date)],now:Date,hold:Bool,boot:Date? = nil) {
        if let boot, boot.timeIntervalSince1970 > 0, boot <= now {
            createdSinceBoot = files.reduce(0) { $0 + ($1.0 >= boot ? 1 : 0) }
        } else {
            createdSinceBoot = nil
        }
        self.hold = hold
        let ages = files.map { now.timeIntervalSince(max($0.0,$0.1)) }
        let created = files.map { now.timeIntervalSince($0.0) }
        latestMinutes = ages.filter { $0 <= 86400 }.min().map { Int($0/60) }
        day = ages.filter { $0 <= 86400 }.count
        hour = ages.filter { $0 <= 3600 }.count
        let limits = [1,6,24,72,168].map { Double($0)*3600 }
        var grouped = [Int](repeating:0,count:limits.count)
        for age in created {
            if let i=limits.firstIndex(where:{ age <= $0 }) { grouped[i]+=1 }
        }
        buckets=grouped
        createdHour=grouped[0]
        createdDay=grouped.prefix(3).reduce(0,+)
        createdWeek=grouped.reduce(0,+)
    }

    static func measured(_ files:[(Date,Date)],now:Date,hold:Bool,boot:Date? = nil) -> Self? {
        func valid(_ d:Date)->Bool { d.timeIntervalSince1970>0 && d<=now }
        guard now.timeIntervalSince1970.isFinite, files.allSatisfy({valid($0.0) && valid($0.1)}) else {return nil}
        return Self(files:files,now:now,hold:hold,boot:boot)
    }
    private struct Stamp:Equatable {
        let volume:dev_t
        let node:ino_t
        let created,modified,changed:timespec
        let size:off_t
        init?(_ file:URL,folder:Bool=false) {
            var info=stat()
            guard lstat(file.path,&info)==0,info.st_mode & S_IFMT == (folder ? S_IFDIR:S_IFREG) else {return nil}
            volume=info.st_dev; node=info.st_ino
            created=info.st_birthtimespec; modified=info.st_mtimespec; changed=info.st_ctimespec; size=info.st_size
        }
        static func == (a:Self,b:Self)->Bool {
            func same(_ x:timespec,_ y:timespec)->Bool { x.tv_sec==y.tv_sec && x.tv_nsec==y.tv_nsec }
            return a.volume==b.volume && a.node==b.node && a.size==b.size &&
                same(a.created,b.created) && same(a.modified,b.modified) && same(a.changed,b.changed)
        }
    }

    // Never open a report. Compare individual metadata twice as in-place
    // changes need not advance the directory change time.
    static func read(at folder: URL = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")) -> Self? {
        scan(folder,between:{})
    }
    static func scan(_ folder:URL,between:()->Void) -> Self? {
        guard let files=validatedDates(at:folder,between:between,include:{_,_ in true}) else {return nil}
        return measured(files,now:Date(),hold:hasHold(),boot:bootTime())
    }
    // The separate engineering preflight may classify historical files.
    // Validate even excluded reports and re-stat everything after classification.
    static func validatedDates(at folder:URL,between:()->Void = {},
                               include:(URL,Date) throws -> Bool) -> [(Date,Date)]? {
        guard let before=Stamp(folder,folder:true),
              let urls=try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[]) else {return nil}
        var records=[(URL,Stamp)]()
        for file in urls where file.pathExtension.lowercased()=="gpurestart" {
            guard let mark=Stamp(file) else {return nil}
            records.append((file,mark))
        }
        between()
        func date(_ v:timespec)->Date {
            Date(timeIntervalSince1970:Double(v.tv_sec)+Double(v.tv_nsec)/1e9)
        }
        let now=Date()
        var dates=[(Date,Date)]()
        for (file,mark) in records {
            let born=date(mark.created), written=date(mark.modified)
            guard born.timeIntervalSince1970>0, written.timeIntervalSince1970>0, born<=now, written<=now,
                  let keep=try? include(file,born) else {return nil}
            if keep { dates.append((born,written)) }
        }
        guard records.allSatisfy({Stamp($0.0)==$0.1}), Stamp(folder,folder:true)==before else {return nil}
        return dates
    }
}

enum Verdict: Int, CaseIterable, Sendable {
    case issue, attention, unknown, good, skipped
    func label(_ l: Lang) -> String {
        switch self {
        case .issue: l.t("异常","Issue")
        case .attention: l.t("需关注","Review")
        case .unknown: l.t("待确认","Unknown")
        case .good: l.t("通过","Pass")
        case .skipped: l.t("不适用","N/A")
        }
    }
}

enum Topic: String, CaseIterable, Sendable, Hashable {
    case resets, hold, memory, heat, metal, archive, driver, firmware, hfi, budget, power, platform, storage, wireless, audio, media
}

struct Finding: Sendable {
    let topic: Topic
    let state: Verdict
    let title, detail: String
    init(_ topic: Topic, _ state: Verdict, _ title: String, _ detail: String) {
        self.topic = topic
        self.state = state
        self.title = title
        self.detail = detail
    }
}

struct IntelClientPressure {
    let total: Int
    let decoders: Int

    static func read() -> Self? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IntelAccelerator"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS,
              iterator != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(iterator) }
        var total = 0, decoders = 0
        while true {
            let child = IOIteratorNext(iterator)
            if child == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(child) }
            total += 1
            let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if creator?.hasSuffix(", VTDecoderXPCServ") == true { decoders += 1 }
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return Self(total: total, decoders: decoders)
    }

    func warning(_ l: Lang) -> String? {
        // XNU IOService::attach waits above kIOServiceBusyMax - 4.
        let capacity = 1023 - 4 + 1
        guard total >= capacity * 9 / 10 else { return nil }
        let source = decoders > 0 ? l.t("其中 VTDecoderXPCServ 占 \(decoders) 个。", " VTDecoderXPCServ accounts for \(decoders).") : ""
        return l.t("核显连接已达 \(total)/\(capacity)，新连接可能等待。", "Integrated GPU connections at \(total)/\(capacity). New connections may stall.")
            + source + l.t("请保存工作，暂停视频播放和分析，关闭相关应用后复查。",
                           " Save your work, pause video playback and analysis, close the affected apps and recheck.")
    }
}

// Capture once per checkup. An exported, older checkup must not silently
// acquire the drivers, kernel or PCI identities of a different boot.
struct MacFieldEvidence: Sendable {
    let cpu: String?
    let gpus: [String]
    let osBuild, darwin: String
    let loaded: [String]?
    var versions: [String:String] = [:]
    var usb: [String:Int] = [:]
    var radio: [String:String] = [:]
    var audio: [String:String] = [:]
    var sleep: [String:Int] = [:]
    var elapsed: Int?
    var kernelEvents: [String:Int] = [:]
    var panel: [String:Int] = [:]

    // Express kernel event times relative to boot, without a machine or boot identifier.
    static func eventOffsets(elapsed: Int, now: Int, sleep: Int?, wake: Int?) -> [String:Int] {
        var result = [String:Int]()
        for (name, event) in [("sleep", sleep), ("wake", wake)] {
            guard let event, event > 0, event <= now, now - event <= elapsed else { continue }
            result[name] = elapsed - (now - event)
        }
        return result
    }

    private static let identifiers = ["as.vit9696.lilu", "as.vit9696.virtualsmc", "org.b00t0x.whateverxe",
                           "as.vit9696.whatevergreen", "as.vit9696.applealc", "cn.laobamac.simplehda",
                           "as.acidanthera.mieze.intelmausi", "com.zxystd.intelbtpatcher",
                           "com.zxystd.airportitlwm", "com.zxystd.itlwm", "com.retropineaple.forbiddenitlwm"]
    static func drivers(_ registry: String) -> [String]? {
        let tokens = Set(registry.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() })
        guard tokens.contains(where: { $0.hasPrefix("com.apple.") }) else { return nil }
        return identifiers.filter(tokens.contains).compactMap { $0.split(separator: ".").last.map(String.init) }.sorted()
    }

    // Only accept a version immediately following the complete bundle ID on the same line.
    static func driverVersions(_ registry: String) -> [String:String] {
        let allowed = Set(identifiers)
        var values = [String:Set<String>]()
        for line in registry.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            for (token, next) in zip(fields, fields.dropFirst()) {
                let id = token.lowercased()
                guard allowed.contains(id), let name = id.split(separator: ".").last,
                      let m = next.wholeMatch(of: #/\(([0-9]{1,4}(?:\.[0-9]{1,3}){0,2}(?:(?:d|a|b|fc|f)[0-9]{1,3})?)\)/#)
                else { continue }
                values[String(name),default:[]].insert(String(m.1))
            }
        }
        return values.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    static func supportedKernel(_ version: String) -> Bool {
        version.wholeMatch(of: #/(?:23|24|25)\.[0-9]{1,3}\.[0-9]{1,3}/#) != nil
    }

    var fields: [String:Any] {
        var value: [String:Any] = ["gpus":gpus]
        if let cpu { value["cpu"] = cpu }
        if let loaded { value["loaded"] = loaded }
        if !versions.isEmpty { value["versions"] = versions }
        if !usb.isEmpty { value["usb"] = usb }
        if !radio.isEmpty { value["radio"] = radio }
        if !audio.isEmpty { value["audio"] = audio }
        if !sleep.isEmpty { value["sleep"] = sleep }
        if let elapsed { value["elapsed"] = elapsed }
        if !kernelEvents.isEmpty { value["kernelEvents"] = kernelEvents }
        if !panel.isEmpty { value["panel"] = panel }
        if osBuild.wholeMatch(of: #/[0-9]{2}[A-Z][0-9]{1,5}[a-z]?/#) != nil { value["osBuild"] = osBuild }
        if Self.supportedKernel(darwin) { value["darwin"] = darwin }
        return value
    }
}

struct Checkup: Sendable {
    let date: Date
    let results: [Finding]
    var flagged: Int { results.filter { $0.state == .issue || $0.state == .attention }.count }
    var summary: String {
        var rows = ["XeControl \(XeRelease.version) · " + date.ISO8601Format()] + results.map {
            "[\($0.state.label(language))] \($0.title) · \($0.detail)"
        }
        if let gpuHistory { rows.append(gpuHistory.timeline(language)) }
        return rows.joined(separator:"\n")
    }
    let language: Lang
    var gpuHistory: GPUHistory? = nil

    var macField: MacFieldEvidence? = nil
    #if XE_CONTROL
    var graphicsCheck: (gpu: String, date: Date, result: StudioResult)?
    #endif

    // Same machine-readable envelope for GUI and CLI. The CLI deliberately
    // exports no device names, narrative, paths, free text, or attachments.
    static func reportFields(host: XeHost, language: Lang, report: Checkup?) -> [String:Any] {
        var fields: [String:Any] = [
            "schema":1, "version":XeRelease.version, "build":XeRelease.build, "host":host.label,
            "osMajor":ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            "intel":host.isIntel, "language":language.rawValue
        ]
        if let report {
            fields["checkedAt"] = report.date.ISO8601Format()
            if host.isIntel, let snapshot = report.macField { fields["macField"] = snapshot.fields }
            fields["findings"] = report.results.map {
                ["topic":$0.topic.rawValue, "verdict":String(describing:$0.state)]
            }
        }
        return fields
    }

    static func capture(_ language: Lang, resets: GPUHistory? = GPUHistory.read(),
                        testGraphics: Bool = false, previous: Self? = nil) -> (SiliconSnapshot, Self) {
        let intel = XeHost.current.isIntel
        let registry = intel ? runTool("/usr/bin/kmutil", ["showloaded","--list-only"], requireSuccess: true) : ""
        let boot = intel ? sys("kern.bootargs") : ""
        let clients = intel ? IntelClientPressure.read() : nil
        let hardware = SiliconSnapshot.capture()
        let basic = evaluate(hardware, intel: intel, registry: registry, boot: boot, resets: resets,
                                   thermal: ProcessInfo.processInfo.thermalState, language: language,
                                   holdWhenUnreadable: resets == nil && GPUHistory.hasHold(),
                                   clients: clients)
        let t = language.t
        var rows = basic.results
        #if XE_CONTROL
        // Only manual checks submit work. A passive refresh may redisplay the
        // last observation on the same GPU, with its original time and language-localized text.
        var graphics = previous?.graphicsCheck
        if graphics?.gpu != hardware.gpu { graphics = nil }
        if let i = rows.firstIndex(where: { $0.topic == .metal }), rows[i].state == .good {
            if testGraphics { graphics = (hardware.gpu, basic.date, StudioResult.guarded(rows)) }
            if let check = graphics {
                let title = rows[i].title + t(" 图形与读回", " graphics and readback")
                let time = check.date.formatted(date:.abbreviated,time:.shortened)
                let prefix = testGraphics ? "" : t("上次体检 ", "Last check ") + time + " · "
                rows[i] = Finding(.metal,check.result.verdict,title,prefix + check.result.message(language))
            }
        }
        #endif
        let audio = intel ? MacFieldAudio.snapshot() : [:]
        let native = intel ? nil : PeripheralSnapshot.capture()
        let alive: Bool? = switch audio["defaultOutput"] {
        case "ready": true
        case "none", "offline", "noStream": audio["devices"] == "0" ? nil : false
        default: native?.outputAlive
        }
        let ready = switch audio["outputTransport"] {
        case "builtIn": t("内建","Built-in")
        case "bluetooth": t("蓝牙","Bluetooth")
        case "hdmi": "HDMI"
        case "displayPort": "DisplayPort"
        case "usb": "USB"
        case "airPlay": "AirPlay"
        default: native?.outputLabel(language) ?? t("在线","Online")
        }
        rows.append(Finding(.audio,alive == true ? .good : alive == false ? .attention : .unknown,
                            t("声音输出","Audio output"),alive == true ? ready :
                            t("在系统设置的「声音」中核对输出设备，再重新体检。",
                              "Check the output device in System Settings > Sound, then run another checkup.")))
        if intel {
            let audit = MediaAudit.capture()
            rows.append(Finding(.media,audit.appLink == .linkedOnDisk ? .good : .attention,
                t("视频组件","Video components"),audit.linkLabel(audit.appLink,language) +
                (audit.appLink == .linkedOnDisk
                 ? t(" · 未运行编解码测试"," · No codec tests run")
                 : t(" · 暂停视频测试，核对视频组件和驱动版本。",
                     " · Pause video tests and verify the video components and driver versions."))))
        }
        var report = Self(date:basic.date,results:rows,language:language,gpuHistory:basic.gpuHistory)
        #if XE_CONTROL
        report.graphicsCheck = graphics
        #endif
        if intel {
            let pci = MacFieldHardware.capture()
            var evidence = MacFieldEvidence(cpu:pci["cpu"] as? String, gpus:pci["gpus"] as? [String] ?? [],
                                               osBuild:sys("kern.osversion"), darwin:sys("kern.osrelease"),
                                               loaded:MacFieldEvidence.drivers(registry))
            if evidence.loaded != nil { evidence.versions = MacFieldEvidence.driverVersions(registry) }
            evidence.usb = MacFieldUSB.snapshot()
            evidence.panel = MacFieldHardware.builtInMode()
            evidence.audio = audio
            evidence.radio = MacFieldRadio.snapshot()
            if let counts = SleepCounts.parse(runTool("/usr/bin/pmset", ["-g","stats"], requireSuccess:true)) {
                evidence.sleep = ["sleep":counts.sleep,"wake":counts.userWake,"darkWake":counts.darkWake]
            }
            // Continuous time includes system sleep. No boot UUID or device identifier leaves this Mac.
            var scale = mach_timebase_info_data_t()
            if mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom > 0 {
                let elapsed = Int(Double(mach_continuous_time()) * Double(scale.numer) / Double(scale.denom) / 1e9)
                func seconds(_ name: String) -> Int? {
                    var stamp = timeval()
                    var size = MemoryLayout<timeval>.size
                    guard sysctlbyname(name, &stamp, &size, nil, 0) == 0,
                          size == MemoryLayout<timeval>.size else { return nil }
                    return stamp.tv_sec
                }
                evidence.elapsed = elapsed
                evidence.kernelEvents = MacFieldEvidence.eventOffsets(elapsed:elapsed, now:Int(Date().timeIntervalSince1970),
                    sleep:seconds("kern.sleeptime"), wake:seconds("kern.waketime"))
            }
            report.macField = evidence
        }
        return (hardware,report)
    }

    static func evaluate(_ s: SiliconSnapshot, intel: Bool, registry: String, boot: String,
                         resets: GPUHistory?, thermal: ProcessInfo.ThermalState, language l: Lang,
                         holdWhenUnreadable: Bool = false, clients: IntelClientPressure? = nil) -> Self {
        let t = l.t
        var rows = [Finding]()
        func add(_ topic: Topic, _ state: Verdict, _ title: String, _ detail: String) { rows.append(Finding(topic,state,title,detail)) }
        func check(_ topic: Topic, _ name: String, _ value: Bool?, _ yes: String, _ no: String, _ unknown: String) {
            add(topic,value.map { $0 ? .good : .attention } ?? .unknown, name, value.map { $0 ? yes : no } ?? unknown)
        }
        let gpu = t("GPU 重启记录","GPU resets")
        if let resets {
            if intel && resets.hold {
                add(.hold,.attention, t("媒体保护","Media hold"), resets.recovery(l))
            }
            if resets.day > 0 {
                add(.resets,resets.createdHour > 0 ? .issue : .attention, gpu,
                    resets.recentSummary(l) + t("暂停压测，在「控制台」核对故障时间和引擎。",
                                                 " Stop stress tests and review the engine and time in Console."))
            } else {
                add(.resets,.good, gpu, resets.recentSummary(l) + (intel && resets.hold
                    ? t("视频测试仍暂停。"," Video tests remain paused.")
                    : t("尚未验证负载下的稳定性。"," Stability under load is unverified.")))
            }
        } else {
            if intel && holdWhenUnreadable { add(.hold,.attention,t("媒体保护","Media hold"),GPUHistory.holdAdvice(l)) }
            add(.resets,.unknown, gpu, t("无法确认近 24 小时的记录。暂停测试，核对系统时间和「控制台」中的报告，再重新体检。",
                                           "Cannot confirm the last 24 hours. Pause testing, check the clock and reports in Console, then run another checkup."))
        }
        if let sample = s.graphics {
            let state: Verdict = switch sample.pressure {
            case .normal: .good
            case .warning: .attention
            case .critical: .issue
            case .unknown: .unknown
            }
            add(.memory,state,t("系统内存","System memory"),sample.pressure.message(l))
        }
        let heat = t("系统温控","Thermal state")
        switch thermal {
        case .critical, .serious: add(.heat,.issue,heat,t("系统报告热压力较高。暂停负载，检查散热。","High thermal pressure. Pause heavy work and check cooling."))
        case .fair: add(.heat,.attention,heat,t("系统温度上升，建议稍后复查。","Elevated thermal state. Check again later."))
        case .nominal: add(.heat,.good,heat,t("macOS 报告热状态正常。","macOS reports nominal thermal state."))
        @unknown default: add(.heat,.unknown,heat,t("未读取热状态。","Thermal state unavailable."))
        }
        let metal = s.metal4 ? "Metal 4" : "Metal 3"
        let supported = s.metal4 ? true : s.metal3
        let warning = intel ? clients?.warning(l) : nil
        let metalDetail = supported == true ?
            t("默认设备报告支持 \(metal)，未验证着色器和归档。","\(metal) reported. Shaders and archives untested.")
            : supported == false ? t("默认设备未报告支持。检查驱动和设备选择。","Not reported. Check the driver and default device.")
            : t("未找到默认图形设备。","No default graphics device.")
        if let warning {
            add(.metal, .attention, t("核显连接接近上限","Integrated GPU connections near capacity"), warning + " " + metalDetail)
        } else {
            add(.metal, supported.map { $0 ? .good : .attention } ?? .unknown, metal, metalDetail)
        }
        if intel {
            if s.legacyArchive {
                add(.archive,.attention,t("Metal 归档","Metal archives"),
                    t("磁盘上有旧版占位组件，不能据此确认缓存命中。已编译的着色器可单独验证。",
                      "A legacy placeholder is present on disk. Cache hits are unverified. Test shaders separately."))
            }
            let tokens = Set(registry.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() })
            let loaded = tokens.contains { $0.hasPrefix("com.apple.") }
            let xe = tokens.contains { $0.hasSuffix(".whateverxe") }
            let green = tokens.contains { $0.hasSuffix(".whatevergreen") }
            let lilu = tokens.contains { $0.hasSuffix(".lilu") }
            let flags = arguments(boot)
            let expected = xe || flags.contains { $0.hasPrefix("-wex-") }
            let driver = t("图形插件","Graphics plug-ins")
            if xe && green {
                add(.driver,.issue,driver,t("WhateverXe 与 WhateverGreen 同时加载。先备份 EFI，在配置检查中排除冲突。","WhateverXe and WhateverGreen loaded together. Back up EFI and inspect it for conflicts."))
            } else if !loaded {
                add(.driver,.unknown,driver,t("内核扩展列表不可用，请核对加载记录。","Loaded extension list unavailable. Verify manually."))
            } else if !expected {
                add(.driver,.skipped,driver,t("未检测到 Xe 配置或驱动。","No Xe configuration or driver detected."))
            } else if !xe || !lilu {
                add(.driver,.issue,driver,t("已请求 Xe，未检测到完整的 Lilu 与 WhateverXe 组合。检查 EFI 加载顺序。","Xe requested. Verify Lilu and WhateverXe in EFI and their load order."))
            } else { add(.driver,.good,driver,t("Lilu 和 WhateverXe 已加载，未发现插件冲突。","Lilu and WhateverXe loaded without a detected conflict.")) }
            if expected {
                check(.firmware,"GuC / HuC",s.firmware,t("固件已启动并认证。尚未验证视频编解码。","Firmware started and authenticated. Video encoding and decoding are unverified."),
                      t("固件探针异常，暂停视频测试并核对固件版本。","Pause media tests and verify firmware versions."),
                      t("驱动未提供完整探针。","No complete driver probe."))
                if flags.contains("-wex-hfi-sched") || s.scheduled != nil {
                    check(.hfi,"HFI",s.scheduled,t("驱动已启用混合核调度。","Hybrid scheduling active."),
                          t("调度未启用，检查混合核支持和启动参数。","Check hybrid CPU support and boot flags."),
                          t("有配置，缺少驱动回读。","Configured without driver confirmation."))
                }
                if flags.contains("-wex-vram-auto") || flags.contains("-wex-vram-12g") || flags.contains(where:{ $0.hasPrefix("wex-vram-mb") }) {
                    let title=t("共享显存预算","Graphics budget")
                    if let r=s.budgetReading {
                        let detail=r.matches ? " · " + BudgetReading.amount(r.target) : ""
                        let state: Verdict = r.conflict || (r.automatic && r.fixed) ? .issue : r.matches ? .good : r.fixed ? .unknown : .attention
                        add(.budget,state,title,r.advice(l)+detail)
                    } else { add(.budget,.unknown,title,t("未取得驱动读数。","Driver reading unavailable.")) }
                }
                add(.power,s.limit == nil ? .unknown : .good, t("功耗上限","Power limit"),
                    s.limit.map { "PL1 · \($0) W" } ?? t("未发现 PL1 接口，可查看系统电源模式。","No PL1 interface. Check system power mode."))
            }
        } else {
            add(.platform,.good,t("Apple 芯片","Apple silicon"),t("使用 macOS 原生图形与调度。","Graphics and scheduling are managed by macOS."))
            if case .lowPower(let enabled) = s.systemPower {
                add(.power,.good,t("低电量模式","Low Power Mode"),enabled ? t("开启","On") : t("关闭","Off"))
            }
        }
        if s.trim.isEmpty { add(.storage,.unknown,"TRIM",t("未获取磁盘状态，请在系统信息中核对。","Check storage in System Information.")) }
        for (i,disk) in s.trim.enumerated() {
            check(.storage,"TRIM · \(i+1)",disk.enabled,t("已启用。","Enabled."),t("未启用。请核对磁盘类型和支持情况。","Disabled. Check disk type and support."),
                  t("未取得明确状态。","No conclusive reading."))
        }
        check(.wireless,"AWDL",s.awdl == true ? true : nil,t("接口就绪。隔空投送仍需双机验证。","Interface ready. AirDrop needs a peer test."),"",
              t("接口未确认就绪。打开 Wi-Fi 和蓝牙后再试。","Interface not confirmed. Check Wi-Fi and Bluetooth."))
        return Self(date:s.date,results:rows.sorted { $0.state.rawValue < $1.state.rawValue },language:l,gpuHistory:resets)
    }
}

enum MacFieldHardware {
    // Only pair the active built-in primary panel. No display identity or mode switch.
    static func builtInMode() -> [String:Int] {
        let id = CGMainDisplayID()
        guard CGDisplayIsBuiltin(id) != 0, CGDisplayIsActive(id) != 0,
              CGDisplayIsInMirrorSet(id) == 0, let mode = CGDisplayCopyDisplayMode(id) else { return [:] }
        var fields = ["width":mode.width, "height":mode.height,
                      "pixelWidth":mode.pixelWidth, "pixelHeight":mode.pixelHeight]
        guard fields.values.allSatisfy({ (1...16384).contains($0) }) else { return [:] }
        let hz = mode.refreshRate
        if (1...1000).contains(hz) { fields["milliHz"] = Int((hz * 1000).rounded()) }
        return fields
    }

    // IORegistry reflects the running EFI configuration. A device-id override
    // can change these values, so they cannot establish physical PCI identity.
    static func capture() -> [String: Any] {
        #if arch(x86_64)
        for flag in ["sysctl.proc_translated", "hw.optional.arm64"] {
            var value: Int32 = 0
            var size = MemoryLayout.size(ofValue: value)
            if sysctlbyname(flag, &value, &size, nil, 0) == 0 {
                guard size == 4, value == 0 else { return [:] }
            } else if errno != ENOENT { return [:] }
        }
        var result: [String: Any] = ["gpus": displayIDs()]
        var bytes = [UInt8](repeating: 0, count: 128)
        var count = bytes.count
        if sysctlbyname("machdep.cpu.brand_string", &bytes, &count, nil, 0) == 0,
           let brand = String(bytes: bytes.prefix(count).prefix { $0 != 0 }, encoding: .ascii),
           let cpu = cpuModel(brand) {
            result["cpu"] = cpu
        }
        return result
        #else
        return [:]
        #endif
    }

    static func cpuModel(_ brand: String) -> String? {
        let pattern = #/\bIntel(?:\(R\))? +Core(?:\(TM\))? +([iI][3579]-[1-9][0-9]{3,4}(?:[Kk][FfSs]?|[Hh][KkQqXx]?|[Gg][147]|[TtEe]|[FfPpUuYySs]|[Xx][Ee]?)?)(?= |$)/#
        guard let match = brand.firstMatch(of: pattern) else { return nil }
        return "i" + match.1.dropFirst().uppercased()
    }

    static func displayID(classCode: Any?, vendor: Any?, device: Any?) -> String? {
        func number(_ value: Any?) -> UInt32? {
            if let data = value as? Data, data.count == 4 {
                return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
            }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return UInt32(exactly: n)
        }
        guard let code = number(classCode), code >> 16 == 3,
              let v = number(vendor), (1..<0xffff).contains(v),
              let d = number(device), d < 0xffff else { return nil }
        return String(format: "%04x:%04x", v, d)
    }

    private static func displayIDs() -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"),
                                           &iterator) == KERN_SUCCESS, iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }
        var ids = [String]()
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if let id = displayID(classCode: property("class-code"), vendor: property("vendor-id"),
                                  device: property("device-id")) { ids.append(id) }
        }
        return IOIteratorIsValid(iterator) != 0 && ids.count <= 32 ? ids.sorted() : []
    }
}
