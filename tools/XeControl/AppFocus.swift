import SwiftUI
import AppKit
import Charts
import CryptoKit
import os

// Opt in per selected target. Each independent baseline gets fresh random
// context. It cannot be used to join unrelated runs by application name.
struct SeriesStamp:Codable,Equatable {
    let series:UUID
    let token:Data
    let paired:Bool
    var valid:Bool { token.count==32 }
    @MainActor init?(_ focus:AppFocus,series:UUID=UUID()) {
        guard let target=focus.target,!focus.ended,focus.buildIsCurrent else {return nil}
        self.series=series
        paired=focus.peer != nil
        var hash=SHA256()
        hash.update(data:Data(series.uuidString.utf8))
        for app in [target,focus.peer].compactMap({$0}) {
            var material=[UInt64](repeating:0,count:7)
            guard xeComparisonImage(app.id,app.birth,&material,7)==1 else {return nil}
            material.withUnsafeBytes { hash.update(bufferPointer:$0) }
        }
        guard focus.buildIsCurrent else {return nil}
        token=Data(hash.finalize())
    }
}

// Count observations only. A direct local stream can be idle or shared.
// No CPU time or I/O bytes are charged to this signal.
struct PairChecks:Codable {
    var seen=0,absent=0,missing=0
    mutating func add(_ value:Int32?) {
        if let value,value>=0 {
            if value>0 { seen+=1 } else { absent+=1 }
        } else { missing+=1 }
    }
    var steady:Bool { seen>=2 && absent==0 && missing==0 }
    func note(_ l:Lang)->String {
        let detail=String(format:l.t("本机直连 · 已核实 %d 次，未见 %d 次，缺测 %d 次。",
                                      "Local link · confirmed %d, unseen %d, unavailable %d. "),seen,absent,missing)
        return detail+l.t("仅说明双方持有相连端点。请求方向、内容和贡献未知，未加计用量。",
                          "Connected endpoints alone cannot identify requests or direction. No usage added.")
    }
}

// The kernel exposes a caller total, not individual XPC operations. A cooperating
// client and service can supply one matching pair per request in the active
// recording. Import is explicit. These are untrusted diagnostics, never an input
// to application totals, attribution of unrelated work or optimization decisions.
struct RequestSummary:Codable,Equatable {
    let count:Int
    let cpuSeconds,peakSeconds:Double
    func note(_ l:Lang)->String {
        String(format:l.t("双端回执匹配 %d 个请求，服务线程 CPU %@，单次最高 %@。单列，不加计。",
                          "%d matching requests. Service thread CPU %@, peak per request %@. Excluded from totals."),
               count,AppBilling.duration(cpuSeconds,l),AppBilling.duration(peakSeconds,l))
    }
}

struct RequestReceipts {
    // XE1 side UUID caller birth service birth begin end thread CPU_ns result_CRC32
    // Receipts are never saved. Rows on the service side can include other clients.
    let seconds:[Double]
    var summary:RequestSummary {
        RequestSummary(count:seconds.count,cpuSeconds:seconds.reduce(0,+),peakSeconds:seconds.max() ?? 0)
    }
    enum Fault:Error { case file, format, pair, interval, identity, total }
    private struct Row {
        let id:UUID
        let pid,service:Int32
        let birth,worker,start,end,thread,ns:UInt64
        let result:UInt32
        init(_ line:Substring,side:Substring) throws {
            let f=line.split(separator:" ",omittingEmptySubsequences:false)
            guard f.count==12,f[0]=="XE1",f[1]==side,f[2].utf8.count==36,let key=UUID(uuidString:String(f[2])),
                  let caller=Int32(f[3]),caller>1,let a=UInt64(f[4]),a>0,
                  let server=Int32(f[5]),server>1,server != caller,let b=UInt64(f[6]),b>0,
                  let lo=UInt64(f[7]),let hi=UInt64(f[8]),lo<hi,a<lo,
                  let tid=UInt64(f[9]),tid>0,let cpu=UInt64(f[10]),
                  let crc=UInt32(f[11]) else { throw Fault.format }
            if side=="C" {
                guard cpu==0 else { throw Fault.format }
            } else {
                guard b<lo,Double(cpu)/1e9<=AppBilling.seconds(hi-lo)+0.000001 else { throw Fault.interval }
            }
            id=key;pid=caller;birth=a;service=server;worker=b;start=lo;end=hi;thread=tid;ns=cpu;result=crc
        }
    }
    static func read(_ url:URL) throws -> Data {
        guard url.isFileURL else {throw Fault.file}
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else {throw Fault.file}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        var s=stat()
        guard fstat(fd,&s)==0,s.st_mode & S_IFMT == S_IFREG,s.st_uid==getuid(),
              (1...1_048_576).contains(s.st_size),
              let data=try file.read(upToCount:Int(s.st_size)+1),data.count==s.st_size else {throw Fault.file}
        return data
    }
    init(_ files:[Data],pid:Int32,birth:UInt64,start:UInt64,end:UInt64,
         billed:Double,current:(Int32)->XeAppCounters?) throws {
        guard files.count==2 else {throw Fault.file}
        var clients=[UUID:Row](), service=[UUID:Row]()
        var sides=Set<Substring>()
        for data in files {
            guard data.count<=1_048_576,data.last==10,let text=String(data:data,encoding:.ascii) else {throw Fault.format}
            let lines=text.dropLast().split(separator:"\n",maxSplits:4096,omittingEmptySubsequences:false)
            guard !lines.isEmpty,lines.count<=4096 else {throw Fault.format}
            let side=lines[0].prefix(5).suffix(1)
            guard (side=="C" || side=="S"),sides.insert(side).inserted else {throw Fault.format}
            for line in lines {
                guard line.utf8.count<=256 else {throw Fault.format}
                let row=try Row(line,side:side)
                if side=="C" {
                    guard row.pid==pid,row.birth==birth,row.start>=start,row.end<=end,
                          clients.updateValue(row,forKey:row.id)==nil else {throw Fault.pair}
                } else {
                    guard service.updateValue(row,forKey:row.id)==nil else {throw Fault.pair}
                }
            }
        }
        guard let first=clients.values.first,
              current(pid)?.birth==birth,let live=current(first.service),live.birth==first.worker else {throw Fault.identity}
        var threads=[UInt64:UInt64](), matches=[UUID:Double]()
        for row in service.values.sorted(by:{$0.start<$1.start}) {
            guard row.service==first.service,row.worker==first.worker,
                  row.start >= threads[row.thread,default:0] else {throw Fault.interval}
            threads[row.thread]=row.end
            if row.pid != pid {continue}
            guard let c=clients[row.id],row.birth==birth,c.service==row.service,c.worker==row.worker,
                  c.start<=row.start,row.end<=c.end,c.result==row.result else {throw Fault.pair}
            matches[row.id]=Double(row.ns)/1e9
        }
        guard matches.count==clients.count else {throw Fault.pair}
        seconds=clients.values.sorted { a,b in
            a.start != b.start ? a.start<b.start : a.id.uuidString<b.id.uuidString
        }.compactMap {matches[$0.id]}
        let total=seconds.reduce(0,+)
        guard billed.isFinite,billed>=0,total<=billed+0.000001,
              total<=AppBilling.seconds(live.cpu)+0.000001 else {throw Fault.total}
    }
}

// Keep the caller's ledger separate. Some billed work can overlap helper CPU.
// A zero on a measured interval differs from an old archive or a lost counter.
struct AppBilling: Codable, Equatable {
    private(set) var cpuSeconds = 0.0, coveredSeconds = 0.0
    private(set) var gaps = 0

    static func seconds(_ ticks:UInt64) -> Double {
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return Double(ticks) * Double(scale.numer) / Double(scale.denom) / 1e9
    }

    mutating func append(_ interval:AppInterval?) {
        guard let interval,let duration = interval.billedSeconds else { gaps += 1; return }
        cpuSeconds += duration
        coveredSeconds += interval.seconds
    }

    static func milliseconds(_ seconds:Double) -> String {
        if seconds > 0 && seconds < 0.000001 { return "<0.001" }
        return String(format:"%.3f",seconds*1000)
    }

    static func duration(_ seconds:Double, _ l:Lang) -> String {
        if seconds < 1 { return milliseconds(seconds) + l.t(" 毫秒"," ms") }
        return String(format:"%.3f",seconds) + l.t(" 秒"," s")
    }

    static func percent(_ cpu:Double) -> String {
        if cpu > 0 && cpu < 0.1 { return "<0.1%" }
        return String(format:"%.1f%%",cpu)
    }

    func evidence(_ l:Lang) -> String {
        guard coveredSeconds > 0 else {
            return l.t("其他进程代办的 CPU 时间缺测。","CPU time billed from other processes was unavailable.")
        }
        var text = String(format:l.t("其他进程代办 CPU %@，覆盖 %@，未计入应用合计。",
                                     "CPU billed from other processes %@ over %@. Excluded from app totals."),
                          Self.duration(cpuSeconds,l),Self.duration(coveredSeconds,l))
        if gaps > 0 { text += String(format:l.t(" 代办缺测 %d 次。"," Missing billed time in %d intervals."),gaps) }
        return text
    }
}

// Sampling is restricted to the selected browser workload. An on-screen
// window is only an app-level signal. It cannot identify the active tab.
enum AppWindowKind:Sendable {
    case ordinary, floating, absent
    static func guidance(_ state:Self?, baseline:Self?, changed:Bool, lang:Lang)->String {
        let t=lang.t
        if changed {
            return t("录制中窗口已切换或缺测。这轮可查看读数，比较时请保持窗口状态重录。",
                     "Window changed or samples are missing. Keep this reading, then repeat with a steady window for comparison.")
        }
        guard let state else {
            return t("暂未确认窗口。请打开要测的页面，等待采样。","Window unknown. Open the test page and wait for a reading.")
        }
        if let baseline, state != baseline {
            return t("窗口状态与基准不同。请恢复原来的窗口状态后重新录制。","Window differs from the baseline. Restore the original window state and record again.")
        }
        switch state {
        case .ordinary: return t("看到普通窗口。请确认要测的标签页在前台。","Ordinary window on screen. Confirm the test tab is in front.")
        case .floating: return t("只看到浮窗。要测普通网页，请先打开浏览器主窗口。","Only a floating window is visible. Open the main browser window to test a regular page.")
        case .absent: return t("屏幕上未见窗口。测前台网页时，请先恢复窗口并切回页面。","No window on screen. For a foreground test, restore the window and return to the page.")
        }
    }
}
struct WindowSamples: Codable, Equatable {
    var shown=0, absent=0, unknown=0
    var floating:Int?

    static func onScreen(_ pid:pid_t)->AppWindowKind? {
        guard pid>0,let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],
            kCGNullWindowID) as? [[String:Any]],!rows.isEmpty else {return nil}
        return classify(pid,rows)
    }
    static func classify(_ pid:pid_t,_ rows:[[String:Any]])->AppWindowKind? {
        var unreadable=rows.isEmpty
        var result=AppWindowKind.absent
        let panel=Int(CGWindowLevelForKey(.floatingWindow))
        for row in rows {
            guard let owner=row[kCGWindowOwnerPID as String] as? Int32 else {unreadable=true;continue}
            guard owner==pid else {continue}
            guard let layer=row[kCGWindowLayer as String] as? Int else {return nil}
            if layer != 0 && layer != panel {continue}
            guard let opacity=row[kCGWindowAlpha as String] as? Double,
                  let box=row[kCGWindowBounds as String] as? [String:Any],
                  let width=box["Width"] as? Double,let height=box["Height"] as? Double else {return nil}
            if opacity>0 && width>0 && height>0 {
                if layer==0 {return .ordinary}
                result = .floating
            }
        }
        return unreadable ? nil:result
    }

    mutating func observe(_ before:AppWindowKind?,_ after:AppWindowKind?) {
        guard let before,before==after else {unknown+=1;return}
        switch before {
        case .ordinary: shown+=1
        case .floating: floating=(floating ?? 0)+1
        case .absent: absent+=1
        }
    }
    func steady(_ count:Int)->AppWindowKind? {
        guard count>0,unknown==0 else {return nil}
        if shown==count && absent==0 && (floating ?? 0)==0 {return .ordinary}
        if absent==count && shown==0 && (floating ?? 0)==0 {return .absent}
        if floating==count && shown==0 && absent==0 {return .floating}
        return nil
    }
    func note(_ l:Lang)->String {
        String(format:l.t("窗口采样 · 普通窗口 %d 次，仅浮窗 %d 次，未见 %d 次，切换或缺测 %d 次。无法判断具体标签页。",
                          "App window · ordinary %d, floating only %d, absent %d, changed or unknown %d. Tab visibility is unknown."),
               shown,floating ?? 0,absent,unknown)
    }
}

// Only this aggregate can enter saved workload history. An application's identity, counters,
// launch time, bundle URL and display name are deliberately absent.
struct AppUsage: Codable {
    let samples, missing: Int
    let seconds, averageCPU, peakMiB, readMiB, writtenMiB: Double
    var busySeconds, ioSeconds:Double?
    // Optional fields preserve old main-only records and their export keys.
    var helperPeak,helperPartial,helperSamples,helperExpected:Int?
    var helperCPU,helperReadMiB,helperWrittenMiB,helperPeakMiB:Double?
    var outsidePeak, servicePeak, webServicePeak, serviceGaps:Int?
    var serviceCPU, serviceSeconds:Double?
    var serviceChanges:ServiceChanges?
    var direct,indirect:DirectSummary?
    var pair:PairChecks?
    var billing:AppBilling?
    var requests:RequestSummary?
    var windowSamples:WindowSamples?
    var scope: AppScope {
        if indirect != nil { return .withRelays }
        if serviceGaps != nil { return .withServices }
        return includesHelpers ? .withHelpers : .mainOnly
    }
    var includesHelpers:Bool { helperPartial != nil }
    func evidence(_ l:Lang) -> String {
        let label = includesHelpers ? l.t("所选进程合计","Selected processes") : l.t("主进程","Main process")
        let values = label + String(format:l.t(" CPU %.1f%% · 内存峰值 %.1f MiB · 磁盘读 / 写 %.1f / %.1f MiB",
                                      " CPU %.1f%% · peak memory %.1f MiB · disk read / write %.1f / %.1f MiB"),
                            averageCPU,peakMiB,readMiB,writtenMiB)
        var text = values + String(format:l.t(" · 覆盖 %.1f 秒 · 缺测 %d 次"," · covered %.1f s · %d missing"),seconds,missing)
        if let partial = helperPartial {
            if let used = helperSamples, used > 0 {
                text += String(format:l.t("。其中辅助进程 CPU %.1f%%，内存峰值 %.1f MiB，读 / 写 %.1f / %.1f MiB，采样 %d/%d 次",
                                          ". Helpers CPU %.1f%%, peak %.1f MiB, read / write %.1f / %.1f MiB, %d/%d samples"),
                               helperCPU ?? 0,helperPeakMiB ?? 0,helperReadMiB ?? 0,helperWrittenMiB ?? 0,used,helperExpected ?? used)
            } else {
                text += l.t("。没有可连续核对的辅助进程，仅计主进程。",". No confirmed helper pairs. Main process only.")
            }
            if partial > 0 {
                text += String(format:l.t(" 辅助进程覆盖不完整 %d 次。"," Incomplete helper coverage in %d intervals."),partial)
            }
        }
        if let outsidePeak, outsidePeak > 0 {
            text += String(format:l.t(" 包外子进程最多 %d 个，未合计。"," Up to %d external children excluded."),outsidePeak)
        }
        if let direct { text += " " + direct.note(l) }
        if let indirect { text += " " + indirect.note(l,relayed:true) }
        if let gaps = serviceGaps {
            text += " " + ServiceDelta.note(l,peak:servicePeak ?? 0,web:webServicePeak ?? 0,
                                          cpu:serviceCPU,seconds:serviceSeconds,missing:gaps)
            if let details=serviceChanges?.note(l) { text += " " + details }
        }
        if let pair { text += " " + pair.note(l) }
        if let billing { text += " " + billing.evidence(l) }
        if let requests { text += " " + requests.note(l) }
        if let windowSamples { text += " " + windowSamples.note(l) }
        return text
    }
}

enum AppScope: Hashable, Sendable {
    case mainOnly, withHelpers, withServices, withRelays
    var services:Bool { self == .withServices || self == .withRelays }
}

// A PID alone is not a sample identity. The start tick, image UUID and
// immediate parent must also match before a delta can affect a user result.
struct AppMembers: Sendable {
    struct Key:Hashable, Sendable {
        let pid,parent:pid_t
        let birth,parentBirth,image0,image1:UInt64
        init(_ item:XeAppMember) {
            pid = item.pid; parent = item.parent
            birth = item.counters.birth; parentBirth = item.parentBirth
            image0 = item.image0; image1 = item.image1
        }
    }
    let root:Key?
    var counters = [Key:XeAppCounters]()
    var partial:Bool
    let outside:Int
    var services:[Key:XeAppCounters]?
    var web = Set<Key>()
    var servicePartial=false
    var direct:[Key:XeAppCounters]?
    var directApps=Set<Key>()
    var directPartial=false
    var indirect:[Key:XeAppCounters]?
    var indirectApps=Set<Key>()
    var indirectPartial=false
    mutating func addRelays(_ list:[XeExternalLink],incomplete:Bool) {
        indirect=[:]
        indirectApps.removeAll()
        indirectPartial=incomplete || directPartial
        guard let root,let direct else { indirectPartial=true;return }
        var seen=Set(counters.keys.map{$0.pid}+direct.keys.map{$0.pid}+[root.pid])
        if let services { seen.formUnion(services.keys.map { $0.pid }) }
        for edge in list {
            let k=Key(edge.member)
            guard k.pid>1,k.birth>=k.parentBirth,k.image0 != 0 || k.image1 != 0,
                  direct.keys.contains(where:{ $0.pid==k.parent && $0.birth==k.parentBirth }),
                  seen.insert(k.pid).inserted else { indirectPartial=true;continue }
            indirect?[k]=edge.member.counters
            if edge.appBundle != 0 { indirectApps.insert(k) }
        }
    }
    mutating func addLinks(_ links:[XeExternalLink],incomplete:Bool) {
        direct=[:]
        directApps.removeAll()
        directPartial=incomplete || partial || links.count != outside
        guard let root else { directPartial=true;return }
        let parents=Set(counters.keys).union([root])
        var seen=Set(parents.map { $0.pid })
        if let services { seen.formUnion(services.keys.map { $0.pid }) }
        for link in links {
            let k=Key(link.member)
            guard k.pid>1, k.birth>=k.parentBirth,k.image0 != 0 || k.image1 != 0,
                  parents.contains(where:{ $0.pid==k.parent && $0.birth==k.parentBirth }),
                  seen.insert(k.pid).inserted else { directPartial=true;continue }
            direct?[k]=link.member.counters
            if link.appBundle != 0 { directApps.insert(k) }
        }
    }
    mutating func addServices(_ list:[XeAppService],incomplete:Bool) {
        services=[:]
        servicePartial=incomplete
        guard let root else { servicePartial=true;return }
        var seen=Set(counters.keys.map { $0.pid })
        seen.insert(root.pid)
        for item in list {
            let k=Key(item.member)
            guard k.pid>1,k.parent==1,k.birth>=root.birth,k.image0 != 0 || k.image1 != 0,
                  seen.insert(k.pid).inserted else { servicePartial=true;continue }
            services?[k]=item.member.counters
            if item.webKit != 0 { web.insert(k) }
        }
    }
    init(_ members:[XeAppMember], partial:Bool = false, outside:Int = 0) {
        root = members.first.map(Key.init)
        self.partial = partial || root == nil
        self.outside = outside
        var accepted = [pid_t:UInt64]()
        for (i,m) in members.enumerated() {
            guard m.pid > 0, m.counters.birth != 0, accepted[m.pid] == nil,
                  m.image0 != 0 || m.image1 != 0,
                  i == 0 || (accepted[m.parent] == m.parentBirth && m.counters.birth >= m.parentBirth) else {
                self.partial = true
                continue
            }
            accepted[m.pid] = m.counters.birth
            if i > 0 { counters[Key(m)] = m.counters }
        }
    }
    static func read(_ pid:pid_t, birth:UInt64, services:Bool=false,relays:Bool=false) -> Self {
        var values = [XeAppMember](repeating:XeAppMember(), count:128)
        var partial:Int32 = 0, outside:Int32 = 0
        var links=[XeExternalLink](repeating:XeExternalLink(),count:services ? 64 : 0)
        var found:Int32=0, truncated:Int32=0
        let n = services ? xeReadAppLinks(pid,birth,&values,128,&partial,&outside,&links,64,&found,&truncated)
                         : xeReadAppMembers(pid,birth,&values,128,&partial,&outside)
        var group=Self(Array(values.prefix(max(0,Int(n)))),partial:partial != 0,outside:Int(outside))
        if services {
            var rows=[XeAppService](repeating:XeAppService(),count:64)
            var missing:Int32=0
            let size=xeReadSharedServices(pid,birth,&rows,64,&missing)
            group.addServices(Array(rows.prefix(max(0,Int(size)))),incomplete:size<0 || missing != 0)
            group.addLinks(Array(links.prefix(max(0,Int(found)))),incomplete:n<0 || truncated != 0)
            if relays {
                var items=[XeExternalLink](repeating:XeExternalLink(),count:64)
                var invalid:Int32=0
                let size=group.directPartial ? -1 : xeReadRelays(pid,birth,&links,found,&items,64,&invalid)
                group.addRelays(Array(items.prefix(max(0,Int(size)))),incomplete:size<0 || invalid != 0)
            }
        }
        return group
    }
}

// Record transitions, never a service identity. One interval with several
// arrivals still counts as just one incomplete measurement.
struct ServiceChanges:Codable {
    var arrived=0,departed=0,webArrived=0,webDeparted=0
    var changed=0,unreadable=0
    var first:Int?
    mutating func observe(_ delta:ServiceDelta,index:Int) {
        guard delta.partial else {return}
        if first==nil {first=index}
        guard let counts=delta.transition else {unreadable+=1;return}
        arrived+=counts.arrived; departed+=counts.departed
        webArrived+=counts.webArrived; webDeparted+=counts.webDeparted
        changed+=1
    }
    func note(_ l:Lang)->String? {
        guard let first else {return nil}
        let t=l.t
        var message=String(format:t("第 %d 个区间起有缺口。","First gap in interval %d. "),first)
        if changed>0 {
            message+=String(format:t("服务成员变化 %d 次，加入 %d、离开 %d。","Membership changed in %d intervals, %d joined and %d left. "),
                            changed,arrived,departed)
        }
        if unreadable>0 {
            message+=String(format:t("%d 个区间无法核实服务读数。","Could not verify service readings for %d intervals. "),unreadable)
        }
        if webArrived>0 || webDeparted>0 {
            message+=String(format:t("其中 WebKit 加入 %d、离开 %d。先打开同一网页，等服务稳定，再在原页面重复操作。",
                                     "WebKit had %d arrivals and %d departures. Load the page first, wait for services to settle, then repeat on the same page."),
                            webArrived,webDeparted)
        } else {
            message+=t("先打开同一项目，等服务稳定后重录。","Open the same project and wait for services to settle before recording again.")
        }
        return message
    }
}

// Service CPU is a separate observation. It cannot establish who requested
// the work. Incomplete pairs are not zero readings.
struct ServiceDelta {
    var count=0, web=0
    var cpu=0.0
    var partial=true
    var transition:ServiceChanges?
    init(_ a:AppMembers?,_ b:AppMembers?) {
        guard let a,let b,let root=a.root,b.root==root,
              let old=a.services,let new=b.services,
              !a.servicePartial,!b.servicePartial else {return}
        let before=Set(old.keys),after=Set(new.keys)
        guard before==after else {
            let joined=after.subtracting(before),left=before.subtracting(after)
            transition=ServiceChanges(arrived:joined.count,departed:left.count,
                                      webArrived:b.web.intersection(joined).count,webDeparted:a.web.intersection(left).count)
            return
        }
        guard a.web==b.web else {return}
        let excluded=Set(a.counters.keys.map{$0.pid}+b.counters.keys.map{$0.pid}+[root.pid])
        var value=0.0
        for (key,x) in old {
            guard !excluded.contains(key.pid), let y=new[key],x.birth==y.birth,y.tick>x.tick,y.cpu>=x.cpu else {return}
            value += 100 * Double(y.cpu-x.cpu)/Double(y.tick-x.tick)
        }
        cpu=value; count=new.count; web=b.web.count; partial=false
    }
    static func note(_ l:Lang,peak:Int,web:Int,cpu:Double?,seconds:Double?,missing:Int) -> String {
        var detail=l.t("未匹配到连续的同组系统服务。","No matching system services across readings.")
        if let cpu,peak>0 {
            detail=String(format:l.t("同组系统服务 CPU %.1f%%，最多 %d 个，含 WebKit 最多 %d 个。",
                                     "System services in this group used %.1f%% CPU, up to %d processes including up to %d WebKit services."),
                          cpu,peak,web)
            if let seconds { detail += String(format:l.t(" 服务覆盖 %.1f 秒。"," Service coverage %.1f s."),seconds) }
        }
        if missing>0 { detail += String(format:l.t(" 有 %d 次服务读数不完整。"," %d incomplete service readings."),missing) }
        return detail+l.t(" 服务可能共享，单独显示，不计入应用合计和诊断。"," Shared work is possible. Excluded from app totals and diagnosis.")
    }
}

// A separate bucket for verified direct external children. Never walk their
// descendants, infer the requestor from a group ID, or add their CPU to app CPU.
struct DirectDelta {
    // Used only in live memory to offer a new observation target.
    var recipients=[AppMembers.Key]()
    var apps=0, tools=0
    var cpu=0.0
    var partial=true
    init(_ a:AppMembers?,_ b:AppMembers?,relayed:Bool=false) {
        guard let a, let b, let root=a.root,b.root==root,
              let old=relayed ? a.indirect:a.direct,let new=relayed ? b.indirect:b.direct,
              !a.directPartial,!b.directPartial,
              Set(old.keys)==Set(new.keys),a.directApps==b.directApps,
              Set(a.counters.keys)==Set(b.counters.keys) else { return }
        var used=Set(a.counters.keys.map { $0.pid }+[root.pid])
        if relayed {
            guard let left=a.direct,let right=b.direct,Set(left.keys)==Set(right.keys),
                  !a.indirectPartial,!b.indirectPartial,a.indirectApps==b.indirectApps else { return }
            used.formUnion(left.keys.map { $0.pid })
        }
        for snapshot in [a,b] {
            if let services=snapshot.services { used.formUnion(services.keys.map { $0.pid }) }
        }
        var value=0.0
        for (key,x) in old {
            guard !used.contains(key.pid),let y=new[key],x.birth==y.birth,
                  y.tick>x.tick,y.cpu>=x.cpu else { return }
            value += 100*Double(y.cpu-x.cpu)/Double(y.tick-x.tick)
        }
        recipients=(relayed ? b.indirectApps:b.directApps).sorted { $0.pid<$1.pid }
        apps=recipients.count
        tools=new.count-apps
        cpu=value
        partial=false
    }
}

struct DirectSummary:Codable {
    static func comparable(_ first:Self?,_ second:Self?) -> Bool {
        guard let first,let second, first.gaps==0,second.gaps==0,
              first.apps==second.apps,first.tools==second.tools else {return false}
        return first.consistent && second.consistent
    }
    private var consistent:Bool {
        guard (0...64).contains(apps),(0...64).contains(tools),
              coverage.isFinite,cpuSeconds.isFinite,cpuSeconds>=0 else {return false}
        if apps==0 && tools==0 {return pairs==0 && coverage==0 && cpuSeconds==0}
        return coverage>0 && pairs>0
    }
    var apps=0,tools=0,pairs=0,gaps=0
    var cpuSeconds=0.0,coverage=0.0
    var average:Double? { coverage>0 ? 100*cpuSeconds/coverage : nil }
    mutating func append(_ delta:DirectDelta,_ seconds:Double) {
        if delta.partial { gaps+=1;return }
        guard delta.apps+delta.tools>0 else { return }
        apps=max(apps,delta.apps);tools=max(tools,delta.tools)
        pairs+=delta.apps+delta.tools
        cpuSeconds+=delta.cpu*seconds/100
        coverage+=seconds
    }
    func note(_ l:Lang,relayed:Bool=false) -> String {
        let t=l.t
        let prefix=relayed ? t("经外部程序再启动","Launched through an external process") : t("直接启动","Direct launches")
        var text=prefix+t(" · 尚无连续读数。"," · No continuous readings.")
        if let average {
            text=prefix+String(format:t(" · 包外应用最多 %d 个，工具最多 %d 个。合计 CPU %.1f%%，覆盖 %.1f 秒。",
                                 " · Up to %d external apps and %d tools used %.1f%% CPU over %.1f s."),
                        apps,tools,average,coverage)
        }
        if gaps>0 { text+=String(format:t(" 启动关系有 %d 个区间无法确认。"," Launch relationship unknown for %d intervals."),gaps) }
        return text
    }
    func guidance(_ l:Lang) -> String? {
        let t=l.t
        if gaps>0 {
            return t("有包外进程无法连续核对。等应用和工具都启动后再录一次。","Some external links could not be followed. Record again once apps and tools are running.")
        }
        guard pairs>0 else { return nil }
        return t("只能确认谁启动了进程，无法确认每项任务来源。包外用量单列。请固定接收方的输入与设置，必要时单独选择接收应用录制。",
                 "Launches are verified, individual requests are unknown. External work stays separate. Keep the receiving app’s input and settings fixed, or record it separately.")
    }
}

struct HelperDelta {
    var cpu = 0.0, memory = 0.0, read = 0.0, written = 0.0, billed = 0.0
    private(set) var billedSeconds:Double? = 0
    var included = 0, expected = 0, outside = 0
    var partial = false
    var service:ServiceDelta?
    var direct,indirect:DirectDelta?
    init(_ a:AppMembers?, _ b:AppMembers?,includeServices:Bool=false) {
        if includeServices {
            service=ServiceDelta(a,b)
            if a?.direct != nil || b?.direct != nil { direct=DirectDelta(a,b) }
            if a?.indirect != nil || b?.indirect != nil {
                indirect=direct?.partial == false ? DirectDelta(a,b,relayed:true) : DirectDelta(nil,nil,relayed:true)
            }
        }
        guard let a,let b,let root = a.root,b.root == root else { partial = true; return }
        partial = a.partial || b.partial
        outside = max(a.outside,b.outside)
        expected = Set(a.counters.keys).union(b.counters.keys).count
        for (key,x) in a.counters {
            guard let y = b.counters[key], x.birth == y.birth, y.tick > x.tick, y.cpu >= x.cpu,
                  y.readBytes >= x.readBytes, y.writtenBytes >= x.writtenBytes else { continue }
            included += 1
            cpu += 100 * Double(y.cpu-x.cpu)/Double(y.tick-x.tick)
            memory += Double(y.footprint)/1048576
            if y.billed >= x.billed {
                billed += 100 * Double(y.billed-x.billed)/Double(y.tick-x.tick)
                if let prior = billedSeconds { billedSeconds = prior + AppBilling.seconds(y.billed-x.billed) }
            } else { billedSeconds = nil }
            read += Double(y.readBytes-x.readBytes)/1048576
            written += Double(y.writtenBytes-x.writtenBytes)/1048576
        }
        partial = partial || included != expected
    }
}

struct AppInterval: Identifiable {
    let id:Date
    let seconds,cpu,memory,read,written,billed:Double
    let billedSeconds:Double?
    let section:Int
    let helpers:HelperDelta?
    init?(_ a:XeAppCounters,_ b:XeAppCounters,time:Date,seconds:Double,section:Int,helpers:HelperDelta? = nil) {
        guard a.birth != 0, a.birth == b.birth, b.tick > a.tick,
              b.cpu >= a.cpu, b.readBytes >= a.readBytes, b.writtenBytes >= a.writtenBytes,
              seconds > 0, seconds < 2.5 else { return nil }
        self.id = time
        self.seconds = seconds
        self.section = section
        self.helpers = helpers
        cpu = 100 * Double(b.cpu-a.cpu)/Double(b.tick-a.tick) + (helpers?.cpu ?? 0)
        memory = Double(b.footprint)/1048576 + (helpers?.memory ?? 0)
        billed = (b.billed >= a.billed ? 100 * Double(b.billed-a.billed)/Double(b.tick-a.tick) : 0) + (helpers?.billed ?? 0)
        if b.billed < a.billed || helpers?.partial == true || (helpers != nil && helpers?.billedSeconds == nil) {
            billedSeconds = nil
        } else {
            billedSeconds = AppBilling.seconds(b.billed-a.billed) + (helpers?.billedSeconds ?? 0)
        }
        read = Double(b.readBytes-a.readBytes)/1048576 + (helpers?.read ?? 0)
        written = Double(b.writtenBytes-a.writtenBytes)/1048576 + (helpers?.written ?? 0)
    }
}

struct AppTotals {
    private(set) var samples = 0, missing = 0
    private var billing = AppBilling()
    private var busy = 0.0, io = 0.0
    private var seconds = 0.0, weighted = 0.0, peak = 0.0, read = 0.0, written = 0.0
    private var helperPeak = 0, helperPartial = 0, helperSamples = 0, helperExpected = 0
    private var helperWeighted = 0.0, helperMemory = 0.0, helperRead = 0.0, helperWrite = 0.0
    private var includesHelpers = false
    private var outsidePeak=0, servicePeak=0, webPeak=0, serviceGaps=0
    private var serviceWeighted=0.0, serviceSeconds=0.0
    private var changes=ServiceChanges()
    private var trackServices=false
    private var direct,indirect:DirectSummary?
    mutating func append(_ value:AppInterval?) {
        billing.append(value)
        guard let value else { missing += 1; return }
        if let h = value.helpers {
            includesHelpers = true
            outsidePeak=max(outsidePeak,h.outside)
            if let d=h.direct {
                if direct==nil { direct=DirectSummary() }
                direct?.append(d,value.seconds)
            }
            if let d=h.indirect {
                if indirect==nil { indirect=DirectSummary() }
                indirect?.append(d,value.seconds)
            }
            if let s=h.service {
                trackServices=true
                if s.partial {
                    serviceGaps+=1
                    changes.observe(s,index:samples+missing+1)
                }
                else if s.count>0 {
                    servicePeak=max(servicePeak,s.count)
                    webPeak=max(webPeak,s.web)
                    serviceWeighted+=s.cpu*value.seconds
                    serviceSeconds+=value.seconds
                }
            }
            helperPeak = max(helperPeak,h.included)
            helperPartial += h.partial ? 1 : 0
            helperSamples += h.included; helperExpected += h.expected
            helperWeighted += h.cpu * value.seconds
            helperMemory = max(helperMemory,h.memory)
            helperRead += h.read; helperWrite += h.written
        }
        samples += 1
        seconds += value.seconds
        if value.cpu >= 80 { busy += value.seconds }
        if value.read + value.written >= 8 * value.seconds { io += value.seconds }
        weighted += value.cpu * value.seconds
        peak = max(peak,value.memory)
        read += value.read
        written += value.written
    }
    var result:AppUsage? {
        guard seconds > 0 else { return nil }
        var usage = AppUsage(samples:samples,missing:missing,seconds:seconds,averageCPU:weighted/seconds,
                        peakMiB:peak,readMiB:read,writtenMiB:written,busySeconds:busy,ioSeconds:io)
        usage.billing = billing
        if includesHelpers {
            usage.outsidePeak=outsidePeak
            usage.direct=direct
            usage.indirect=indirect
            if trackServices {
                usage.serviceGaps=serviceGaps
                if serviceGaps>0 {usage.serviceChanges=changes}
                usage.servicePeak=servicePeak;usage.webServicePeak=webPeak
                if serviceSeconds>0 { usage.serviceCPU=serviceWeighted/serviceSeconds;usage.serviceSeconds=serviceSeconds }
            }
            usage.helperPeak = helperPeak; usage.helperPartial = helperPartial
            usage.helperSamples = helperSamples; usage.helperExpected = helperExpected
            if helperSamples > 0 {
                usage.helperCPU = helperWeighted/seconds; usage.helperPeakMiB = helperMemory
                usage.helperReadMiB = helperRead; usage.helperWrittenMiB = helperWrite
            }
        }
        return usage
    }
}

// One queue per menu snapshot, shared by all its entries. Events are one-shot:
// polling A must permanently invalidate B too if B exited or changed image.
final class BuildWatch:Sendable {
    private struct State:Sendable {
        var invalid = Set<pid_t>()
        var failed = false
    }
    private let state = OSAllocatedUnfairLock(initialState:State())
    private let fd:Int32
    init?(_ entries:inout [XeAppMember]) {
        let count=Int32(entries.count)
        fd=xeBuildWatch(&entries,count)
        if fd<0 { return nil }
    }
    deinit { if fd>=0 { close(fd) } }
    var failed:Bool { state.withLock { $0.failed } }
    func read(_ expected:XeAppMember) -> XeAppCounters? {
        state.withLock { state in
            guard !state.failed,!state.invalid.contains(expected.pid) else { return nil }
            var changed=[Int32](repeating:0,count:64)
            var counters=XeAppCounters()
            let n=xeBuildPoll(fd,expected,&counters,&changed,64)
            guard n>=0 else { state.failed=true;return nil }
            state.invalid.formUnion(changed.prefix(Int(n)))
            guard counters.birth==expected.counters.birth,!state.invalid.contains(expected.pid) else {
                state.invalid.insert(expected.pid)
                return nil
            }
            return counters
        }
    }
}

struct BuildPin:Sendable {
    let watch:BuildWatch
    let root:XeAppMember
    func read() -> XeAppCounters? { watch.read(root) }
}

// The producer reads counters on the system sampler clock. A slow main thread
// cannot replay fresh process counters with old system timestamps.
final class AppMeter:Sendable {
    struct Sample:Sendable {
        let token:UUID
        let value:XeAppCounters?
        let date:Date
        let uptime:Double
        var members:AppMembers?
        var link:Int32?
        var onScreen:AppWindowKind?
    }
    private let request = OSAllocatedUnfairLock<(pid_t,UUID,AppScope,AppFocus.Target?,Bool,BuildPin?)?>(initialState:nil)
    func bind(_ pid:pid_t?,scope:AppScope = .mainOnly,peer:AppFocus.Target?=nil,windows:Bool=false,build:BuildPin?=nil) -> UUID {
        let token = UUID()
        request.withLock { $0 = pid.map { ($0,token,scope,peer,windows,build) } }
        return token
    }
    func capture() -> Sample? {
        guard let (pid,token,scope,peer,windows,build) = request.withLock({ $0 }) else { return nil }
        let value:XeAppCounters?
        if let build { value = build.root.pid==pid ? build.read() : nil }
        else { value=AppFocus.read(pid) }
        let date = Date(), uptime = ProcessInfo.processInfo.systemUptime
        let members = scope != .mainOnly ? value.map { AppMembers.read(pid,birth:$0.birth,services:scope.services,relays:scope == .withRelays) } : nil
        let link=peer.flatMap { app in value.map { xeLocalPair(pid,$0.birth,app.id,app.birth) } }
        let onScreen=windows && value != nil ? WindowSamples.onScreen(pid):nil
        if let build, (members != nil || link != nil || windows), build.read()==nil {
            return Sample(token:token,value:nil,date:date,uptime:uptime)
        }
        return Sample(token:token,value:value,date:date,uptime:uptime,members:members,link:link,onScreen:onScreen)
    }
}

struct InspectionPolicy {
    enum Mode { case paired, gentle, stopped }
    private(set) var mode:Mode
    private(set) var crowded = 0, spare = 0
    private var changed:Double = -.infinity
    init(interactive:Bool) { mode = interactive ? .gentle : .paired }
    // A signal controls admission of XeControl's own read-only jobs. Never touch
    // QoS, affinity, scheduling priorities or power limits of an observed app.
    mutating func step(at now:Double, delayMS:Double, cpu:Double?, pressure:MemoryLevel, hot:Bool, interactive:Bool) {
        guard mode != .stopped else { return }
        if hot || pressure == .critical { mode = .stopped; return }
        guard let cpu, (0...100).contains(cpu), pressure == .normal, delayMS.isFinite, delayMS >= 0 else {
            mode = .gentle; crowded = 0; spare = 0; changed = now; return
        }
        let fraction = delayMS / (1000/60.0)
        crowded = fraction >= 0.80 || cpu >= 85 ? crowded + 1 : 0
        spare = !interactive && fraction <= 0.60 && cpu <= 65 ? spare + 1 : 0
        if interactive && mode == .paired {
            mode = .gentle; changed = now; spare = 0
        } else if now - changed >= 0.100 {
            if mode == .paired && crowded >= 2 { mode = .gentle; changed = now; spare = 0 }
            if mode == .gentle && spare >= 4 && !interactive { mode = .paired; changed = now; crowded = 0 }
        }
    }
}

enum InspectionJob:String, CaseIterable, Sendable {
    case device, components, gpu, audio, scheduler, memory
    func run(_ l:Lang) -> InspectionResult {
        let t = l.t
        switch self {
        case .device:
            let disk = BootVolume.read()
            return InspectionResult(self,.devices,t("数据卷剩余空间","Data volume free"),
                                    disk?.free.map { ByteCountFormatter.string(fromByteCount:Int64(clamping:$0),countStyle:.file) })
        case .components:
            let audit = MediaAudit.capture()
            return InspectionResult(self,.bench,t("随包媒体依赖","Bundled media dependencies"),audit.linkLabel(audit.appLink,l),
                                    attention:audit.appLink != .linkedOnDisk)
        case .gpu:
            let gpu = GPUHistory.read()
            return InspectionResult(self,.diagnostics,t("24 小时内变动的图形报告","GPU reports changed in 24h"),gpu.map { String($0.day) },
                                    attention:gpu == nil || (gpu?.day ?? 0) > 0)
        case .audio:
            let devices = PeripheralSnapshot.capture()
            return InspectionResult(self,.devices,t("默认音频输出","Default audio output"),devices.outputAlive.map {
                $0 ? t("可用","Available") : t("未就绪","Not ready")
            },attention:devices.outputAlive == false)
        case .scheduler:
            let current = Scheduling.capture()
            return InspectionResult(self,.performance,t("混合核调度接口","Hybrid scheduling interface"),
                                    current.active ? t("已启用","Active") : t("未报告启用","Not reported active"))
        case .memory:
            let level = GraphicsMemory.read().pressure
            return InspectionResult(self,.graphics,t("内存压力","Memory pressure"),level == .unknown ? nil : level.message(l),attention:level != .normal)
        }
    }
}

struct InspectionResult: Sendable, Identifiable {
    let id:InspectionJob
    let page:SectionTab
    let name:String
    let value:String?
    let attention:Bool
    init(_ id:InspectionJob,_ page:SectionTab,_ name:String,_ value:String?,attention:Bool = false) {
        self.id = id; self.page = page; self.name = name; self.value = value; self.attention = attention
    }
}

@MainActor final class AppFocus:ObservableObject {
    struct Target: Identifiable, Sendable {
        let id:pid_t
        let name:String
        let birth:UInt64
        var build:BuildPin?
    }
    private var selectedBuild:BuildPin?
    var tracksBuild:Bool { selectedBuild != nil }
    var buildIsCurrent:Bool { selectedBuild == nil || selectedBuild?.read() != nil }
    static func buildRoots() -> [Target]? {
        var entries=[XeAppMember](repeating:XeAppMember(),count:64)
        let n=xeBuildRoots(&entries,64)
        guard n>=0 else {return nil}
        guard n>0 else {return []}
        entries=Array(entries.prefix(Int(n)))
        guard let watch=BuildWatch(&entries) else {return nil}
        let roots:[Target]=entries.sorted { $0.counters.birth > $1.counters.birth }.compactMap {
            let pin=BuildPin(watch:watch,root:$0)
            guard $0.pid>1,pin.read() != nil else {return nil}
            return Target(id:$0.pid,name:"xcodebuild · PID \($0.pid)",birth:$0.counters.birth,build:pin)
        }
        return watch.failed ? nil : roots
    }
    @discardableResult func chooseBuild(_ root:Target) -> Bool {
        guard !recording,!running,let pin=root.build,pin.root.pid==root.id,
              pin.root.counters.birth==root.birth,pin.read() != nil else {return false}
        return choose(root.id,name:"xcodebuild · PID \(root.id)",expectedBirth:root.birth,build:pin)
    }
    @Published private(set) var scope:AppScope = .mainOnly
    @Published private(set) var target: Target?
    @Published private(set) var peer:Target?
    @Published private(set) var pair=PairChecks()
    @Published var checkSeries=false
    @discardableResult func selectPeer(_ pid:pid_t?,name:String="") -> Bool {
        guard !recording,!running,!ended,let target else { return false }
        if let pid {
            guard pid != target.id,let info=Self.read(pid) else {return false}
            var words=[UInt64](repeating:0,count:7)
            guard xeComparisonImage(pid,info.birth,&words,7)==1 else {return false}
            peer=Target(id:pid,name:name,birth:info.birth)
        } else { peer=nil }
        reset();rebind()
        return true
    }
    @Published private(set) var samples = [AppInterval]()
    @Published private(set) var unavailable = false
    @Published private(set) var ended = false
    @Published private(set) var running = false
    @Published private(set) var findings = [InspectionResult]()
    @Published private(set) var policy:InspectionPolicy?
    @Published private(set) var widths = [Int]()
    @Published private(set) var stopped = false
    @Published private(set) var scanDate: Date?
    private(set) var language:Lang?
    private(set) var scanKind:Workload?
    private var worker: Task<Void,Never>?
    private var priorMembers:AppMembers?
    private var rootIdentity:AppMembers.Key?
    private var previous: XeAppCounters?
    private var lastTick:Double?
    private var lastDate:Date?
    private var visible = 0
    var livePoint:AppInterval? { samples.last?.section == section ? samples.last : nil }
    // Guidance only. Never drop a cold start or modify the recorded window.
    static let settledIntervals=3
    func settledServices(now:Date=Date())->Int {
        guard scope.services,!ended,!unavailable,let last=livePoint,
              now>=last.id,now.timeIntervalSince(last.id)<2.5 else {return 0}
        var result=0
        for item in samples.reversed().prefix(Self.settledIntervals) {
            guard item.section==section,let helpers=item.helpers,!helpers.partial,
                  let service=helpers.service,!service.partial,service.count>0 else {break}
            result+=1
        }
        return result
    }
    func visibility(_ shown:Bool) {
        visible = max(0,visible + (shown ? 1 : -1))
        if !recording { interrupt() }
    }
    private var previewBrowser = false
    @Published private(set) var previewWindow:AppWindowKind?
    func preview(_ browser:Bool) {
        guard browser != previewBrowser else { return }
        previewBrowser = browser
        if !recording { interrupt() }
    }
    private func rebind() {
        previewWindow = nil
        let windows = recording ? windowSamples != nil : (previewBrowser && visible > 0)
        token = meter.bind((recording || visible > 0) && !ended ? target?.id : nil,scope:scope,
                           peer:peer,windows:windows,build:selectedBuild)
    }
    private var section = 0
    private var totals = AppTotals()
    @Published private(set) var receipts:RequestReceipts?
    private var receiptStart:UInt64?
    func attachReceipts(_ files:[Data]) throws {
        guard recording,!ended,scope == .mainOnly,receipts==nil,let target,
              let first=receiptStart,let end=previous?.tick,
              let usage=totals.result,usage.missing==0,let billing=usage.billing,billing.gaps==0
        else {throw RequestReceipts.Fault.interval}
        receipts=try RequestReceipts(files,pid:target.id,birth:target.birth,start:first,end:end,
                                     billed:billing.cpuSeconds,current:Self.read)
    }
    private var windowSamples:WindowSamples?
    private var previousWindow:AppWindowKind?
    private var recording = false
    private var began:Date?
    var windowInterrupted:Bool {
        guard recording,let windowSamples else { return false }
        return totals.missing > 0 || (totals.samples > 0 && windowSamples.steady(totals.samples) == nil)
    }
    var summary:AppUsage? {
        var value=totals.result
        value?.windowSamples=windowSamples
        value?.requests=receipts?.summary
        if peer != nil { value?.pair=pair }
        return value
    }
    let meter = AppMeter()
    private var token = UUID()
    nonisolated static func read(_ pid:pid_t) -> XeAppCounters? {
        var value = XeAppCounters()
        return xeReadAppCounters(pid,&value) == 1 ? value : nil
    }
    @discardableResult func choose(_ pid:pid_t?,name:String = "",expectedBirth:UInt64?=nil) -> Bool {
        choose(pid,name:name,expectedBirth:expectedBirth,build:nil)
    }
    private func choose(_ pid:pid_t?,name:String,expectedBirth:UInt64?,build:BuildPin?) -> Bool {
        guard !recording, !running else { return false }
        if let expectedBirth {
            guard let pid,Self.read(pid)?.birth==expectedBirth else { return false }
        }
        reset()
        target=nil; peer=nil; selectedBuild=nil; checkSeries=false
        token=meter.bind(nil)
        if let pid {
            let value:XeAppCounters?
            if let build { value=build.read() } else { value=Self.read(pid) }
            guard let value,expectedBirth==nil || value.birth==expectedBirth else { unavailable=true; return false }
            selectedBuild=build
            if build != nil {scope = .mainOnly}
            // Saved in-memory targets carry no event descriptor or image identity.
            target=Target(id:pid,name:name,birth:value.birth)
            rebind()
        }
        return true
    }
    @discardableResult func setScope(_ value:AppScope) -> Bool {
        guard !recording,!running,!ended else { return false }
        if scope == value { return true }
        scope = value
        reset()
        rebind()
        return true
    }
    private func reset() {
        previewWindow=nil
        receiptStart=nil;receipts=nil
        pair=PairChecks()
        rootIdentity = nil
        priorMembers = nil; previous = nil; lastTick = nil; lastDate = nil; totals = AppTotals()
        unavailable = false; ended = false; samples = []; section = 0
        findings = []; widths = []; policy = nil; stopped = false; scanDate = nil
    }
    func record(_ start:Date?,browser:Bool=false) {
        began = start
        receiptStart=nil;receipts=nil
        pair=PairChecks()
        recording = start != nil
        windowSamples=recording && browser && target != nil ? WindowSamples():nil
        previousWindow=nil
        if !recording && ended { target = nil; selectedBuild=nil; peer=nil; checkSeries=false; ended = false; unavailable = false; samples = [] }
        rebind()
        totals = AppTotals()
        priorMembers = nil; previous = nil
        lastTick = nil
        lastDate = nil
        section += 1
    }
    func interrupt() {
        priorMembers = nil; previous = nil; lastTick = nil; lastDate = nil; section += 1
        rebind()
    }
    func accept(_ sample:AppMeter.Sample) {
        guard sample.token == token else { return }
        if peer != nil,sample.date >= (began ?? .distantPast) { pair.add(sample.link) }
        consume(sample.value,date:sample.date,uptime:sample.uptime,members:sample.members,onScreen:sample.onScreen)
    }
    // samples already holds only the current process and scope.
    func billedSeconds(before end:Date) -> Double {
        samples.filter { (0..<60).contains(end.timeIntervalSince($0.id)) }.reduce(0) { $0 + ($1.billedSeconds ?? 0) }
    }

    func consume(_ value:XeAppCounters?,date:Date,uptime:Double,members:AppMembers? = nil,onScreen:AppWindowKind?=nil) {
        guard let target, !ended, date >= (began ?? .distantPast) else { return }
        let identity = members?.root
        guard let value,value.birth == target.birth,
              identity == nil || (identity?.pid == target.id && identity?.birth == target.birth &&
                                  (rootIdentity == nil || rootIdentity == identity)) else {
            ended = true
            unavailable = true
            interrupt()
            if recording { totals.append(nil) }
            return
        }
        if let identity { rootIdentity = identity }
        if recording && receiptStart == nil {receiptStart=value.tick}
        if (recording ? windowSamples != nil : previewBrowser && visible > 0), previewWindow != onScreen {
            previewWindow = onScreen
        }
        defer { priorMembers = members; previous = value; lastTick = uptime; lastDate = date; previousWindow=onScreen }
        guard let previous, let lastTick, let lastDate else { return }
        let helpers = scope != .mainOnly ? HelperDelta(priorMembers,members,includeServices:scope.services) : nil
        let interval = AppInterval(previous,value,time:date,seconds:uptime-lastTick,section:section,helpers:helpers)
        let wall = date.timeIntervalSince(lastDate)
        guard let interval, wall > 0, wall < 2.5 else {
            if recording { totals.append(nil) }
            if date <= (samples.last?.id ?? .distantPast) { samples = [] }
            section += 1; unavailable = true; return
        }
        if recording { totals.append(interval); windowSamples?.observe(previousWindow,onScreen) }
        samples = Array((samples+[interval]).filter { date.timeIntervalSince($0.id) <= 60 }.suffix(61))
        unavailable = false
    }

    func cancel() { worker?.cancel() }
    func inspect(_ kind:Workload,history:TrendHistory,lang:Lang) {
        guard !running else { return }
        scanKind = kind; language = lang; scanDate = Date()
        running = true; stopped = false; findings = []; widths = []
        policy = InspectionPolicy(interactive:kind.interactive)
        worker = Task {
            defer { running = false; worker = nil }
            var pending = InspectionJob.allCases
            var last = Counters.cpuTicks()
            while !pending.isEmpty && !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(120)) } catch { break }
                let next = Counters.cpuTicks()
                var percent:Double?
                if let last, let next, next.busy >= last.busy, next.idle >= last.idle {
                    let busy = Double(next.busy-last.busy), total = busy + Double(next.idle-last.idle)
                    if total > 0 { percent = 100 * busy / total }
                }
                last = next
                let signals = await Task.detached(priority:.utility) {
                    let pressure = GraphicsMemory.read().pressure
                    let stamp = DispatchTime.now().uptimeNanoseconds
                    let elapsed = await MainActor.run { Double(DispatchTime.now().uptimeNanoseconds-stamp)/1e6 }
                    return (pressure,elapsed)
                }.value
                guard !Task.isCancelled else { break }
                let active = !ended && target.map {
                    $0.id == NSWorkspace.shared.frontmostApplication?.processIdentifier && Self.read($0.id)?.birth == $0.birth
                } == true
                let hot = [.serious,.critical].contains(ProcessInfo.processInfo.thermalState)
                let interactive = kind.interactive && (target == nil || active)
                policy?.step(at:ProcessInfo.processInfo.systemUptime,delayMS:signals.1,
                             cpu:history.paused ? nil : percent,pressure:signals.0,hot:hot,interactive:interactive)
                guard let mode = policy?.mode, mode != .stopped else { break }
                let jobs = Array(pending.prefix(mode == .paired ? 2 : 1))
                widths.append(jobs.count)
                pending.removeFirst(jobs.count)
                let results = await withTaskGroup(of:InspectionResult.self) { group in
                    for job in jobs {
                        group.addTask {
                            await withCheckedContinuation { continuation in
                                DispatchQueue.global(qos:mode == .paired ? .utility : .background).async {
                                    continuation.resume(returning:job.run(lang))
                                }
                            }
                        }
                    }
                    var rows = [InspectionResult]()
                    for await result in group { rows.append(result) }
                    return rows.sorted { jobs.firstIndex(of:$0.id)! < jobs.firstIndex(of:$1.id)! }
                }
                if Task.isCancelled { break }
                findings += results
            }
            stopped = findings.count != InspectionJob.allCases.count
        }
    }
}

private struct RequestImport:View {
    let lang:Lang
    @ObservedObject var focus:AppFocus
    @State private var failed=false
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            if let detail=focus.receipts {
                DisclosureGroup(detail.summary.note(lang)) {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:3) {
                            ForEach(detail.seconds.indices,id:\.self) { index in
                                Text("#\(index+1)   "+AppBilling.duration(detail.seconds[index],lang))
                            }
                        }
                    }.frame(maxHeight:120).monospacedDigit()
                }
            } else {
                Button(lang.t("核对请求回执…","Match request receipts…")) {
                    let panel=NSOpenPanel()
                    panel.canChooseDirectories=false
                    panel.allowsMultipleSelection=true
                    panel.message=lang.t("选择本次录制中调用方和共享服务各自导出的两份 XE1 回执。仅作辅助观察。",
                                         "Select two XE1 receipts for this recording, one from the client and one from the service. For diagnostics only.")
                    panel.begin { result in
                        guard result == .OK else {return}
                        do {
                            guard panel.urls.count==2 else {throw RequestReceipts.Fault.file}
                            try focus.attachReceipts(panel.urls.map(RequestReceipts.read))
                            failed=false
                        } catch {failed=true}
                    }
                }
                if failed {
                    Text(lang.t("回执不完整、进程已更换或采样不匹配。未分摊服务用量。",
                                "Receipts, processes or samples did not match. No service CPU was assigned."))
                        .foregroundStyle(.orange)
                }
            }
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
    }
}

struct AppFilterMenu:View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    @ObservedObject var focus:AppFocus
    @State private var apps = [NSRunningApplication]()
    @State private var builds = [AppFocus.Target]()
    private func t(_ zh:String,_ en:String)->String { lang.t(zh,en) }
    private func listApps() {
        apps = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier > 0 && $0.localizedName != nil
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }
    @State private var buildNotice = ""
    @State private var manualScan: Date?
    private func listBuilds() {
        let list = AppFocus.buildRoots()
        builds = list ?? []
        buildNotice = list == nil ? t("无法核实进程","Could not verify processes") :
            t("找到 \(builds.count) 个进程","\(builds.count) processes found")
        buildNotice += " · " + Date().formatted(date:.omitted,time:.standard)
    }
    private var currentLabel:String { focus.target?.name ?? t("全局指标","Global metrics") }
    var body:some View {
        Menu {
            Button { focus.choose(nil) } label: {
                Label(t("全局指标（所有应用）","Global metrics (all apps)"),
                      systemImage:focus.target == nil ? "checkmark" : "globe")
            }
            if history.workload == .compiling {
                Divider()
                Button(t("刷新 xcodebuild 进程","Refresh xcodebuild processes")) {
                    listBuilds()
                    manualScan = Date()
                }
                if !buildNotice.isEmpty { Text(buildNotice) }
                ForEach(builds) { root in
                    Button(root.name) {
                        if !focus.chooseBuild(root) { listBuilds() }
                    }
                }
            }
            Divider()
            ForEach(apps,id:\.processIdentifier) { app in
                Button(app.localizedName ?? "—") {
                    guard !app.isTerminated else { listApps(); return }
                    focus.choose(app.processIdentifier,name:app.localizedName ?? "—")
                }
            }
        } label: {
            Label(manualScan == nil ? currentLabel : buildNotice,
                  systemImage:focus.target == nil ? "globe" : "app.dashed")
                .lineLimit(1)
        }
        .task(id:manualScan) {
            guard manualScan != nil else { return }
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            manualScan = nil
        }
        .disabled(history.start != nil || focus.running)
        .accessibilityLabel(t("按应用筛选","Filter by app"))
        .accessibilityValue(currentLabel)
        .help(t("选择应用后查看应用读数；四张实时图仍标明为全局指标。",
                "Choose an app for app-level readings; the four live charts stay explicitly global."))
        .onAppear {
            listApps()
            if history.workload == .compiling { listBuilds() }
        }
        .onChange(of:history.workload) { _,kind in
            manualScan = nil
            if kind == .compiling { listBuilds() } else { builds=[] }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didLaunchApplicationNotification)) { _ in listApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didTerminateApplicationNotification)) { _ in listApps() }
    }
}

struct AppFocusCard:View {
    let lang:Lang
    @ObservedObject var history:TrendHistory
    @ObservedObject var focus:AppFocus
    let navigate:((SectionTab)->Void)?
    var engineeringMode:Bool = XeMode.defaultEngineering
    var showsAppFilter:Bool = true
    @State private var apps = [NSRunningApplication]()
    @State private var builds = [AppFocus.Target]()
    @State private var buildNotice = ""
    private func listBuilds() {
        defer { buildNotice += " · " + Date().formatted(date:.omitted,time:.standard) }
        guard let list=AppFocus.buildRoots() else {
            builds=[]
            buildNotice=t("无法核实 xcodebuild 进程，稍后请刷新。","Could not verify xcodebuild processes. Refresh later.")
            return
        }
        builds=list
        buildNotice=t("找到 \(list.count) 个 xcodebuild 进程","\(list.count) xcodebuild processes found")
    }
    @State private var expanded = true
    @State private var metric = 0
    private func t(_ zh:String,_ en:String)->String { lang.t(zh,en) }
    private func listApps() {
        apps = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier > 0 && $0.localizedName != nil
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }
    private var selection:some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                appSelector
                Spacer(minLength: 12)
                inspectionControl
            }
            VStack(alignment: .leading, spacing: 8) {
                appSelector
                inspectionControl
            }
        }
    }
    private var appSelector:some View {
        HStack {
            Menu {
                Button(t("仅全机","System only")) { buildNotice="";focus.choose(nil) }
                if history.workload == .compiling {
                    Divider()
                    Button(t("刷新 xcodebuild 进程列表","Refresh xcodebuild processes")) { listBuilds() }
                    if !buildNotice.isEmpty { Text(buildNotice) }
                    ForEach(builds) { root in
                        Button(root.name) {
                            if focus.chooseBuild(root) { builds=[];buildNotice="" }
                            else {
                                listBuilds()
                                buildNotice=t("该进程已结束、更换程序或无法核实，请重新选择。","Process ended, changed or could not be verified. Select it again.")
                            }
                        }
                    }
                }
                Divider()
                ForEach(apps,id:\.processIdentifier) { app in
                    Button(app.localizedName ?? "—") {
                        guard !app.isTerminated else { listApps(); return }
                        buildNotice=""
                        focus.choose(app.processIdentifier,name:app.localizedName ?? "—")
                    }
                }
            } label: {
                Label(focus.target?.name ?? t("选择运行中的应用","Choose a running app"),systemImage:"app.dashed")
                    .lineLimit(1)
            }.frame(maxWidth:250,alignment:.leading).disabled(history.start != nil || focus.running)
            if focus.target != nil {
                Button(t("停止跟踪","Detach")) { focus.choose(nil) }.buttonStyle(.bordered).disabled(history.start != nil || focus.running)
            }
        }
    }
    @ViewBuilder private var inspectionControl:some View {
        if engineeringMode {
            if focus.running {
                HStack {
                    ProgressView().controlSize(.small)
                    Button(t("取消巡检","Cancel inspection")) { focus.cancel() }
                }
            }
        }
    }
    private func tile(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:20,weight:.semibold,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var metrics:[String] { ["CPU",t("内存","Memory"),t("磁盘读写","Disk I/O")] }
    private func unit(_ item:AppInterval) -> Double {
        switch metric {
        case 1: item.memory
        case 2: (item.read+item.written)/item.seconds
        default: item.cpu
        }
    }
    @ViewBuilder private var scopePicker:some View {
        if focus.target != nil && !focus.ended {
            VStack(alignment: .leading, spacing: 5) {
                Picker(t("观察范围","Track"),selection:Binding(get:{ focus.scope.services ? AppScope.withServices : focus.scope },set:{ _ = focus.setScope($0) })) {
                    Text(t("仅主进程","Main process")).tag(AppScope.mainOnly)
                    Text(t("含辅助进程","With helpers")).tag(AppScope.withHelpers)
                    Text(t("另看同组服务","Show services too")).tag(AppScope.withServices)
                }
                .frame(maxWidth: 300)
                .disabled(history.start != nil || focus.running)
                if history.start != nil {
                    Label(t("录制时范围固定","Fixed during recording"),systemImage:"lock").font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    @ViewBuilder private func launchDetails(_ delta:DirectDelta?,_ seconds:Double,relayed:Bool) -> some View {
        if let d=delta, d.partial || d.apps+d.tools>0 {
                var summary=DirectSummary()
                let _=summary.append(d,seconds)
                Label(summary.note(lang,relayed:relayed),systemImage:relayed ? "arrow.triangle.branch":"arrow.up.forward.app")
                ForEach(d.recipients.prefix(6),id:\.self) { target in
                    if let app=apps.first(where:{ $0.processIdentifier==target.pid }),
                       !app.isTerminated,let name=app.localizedName,AppFocus.read(target.pid)?.birth==target.birth {
                        if relayed,let middle=apps.first(where:{ $0.processIdentifier==target.parent }),
                           !middle.isTerminated,let middleName=middle.localizedName,
                           AppFocus.read(target.parent)?.birth==target.parentBirth {
                            Text(middleName+" → "+name).lineLimit(1).truncationMode(.middle)
                        }
                        Button(t("单独观察 ","Observe separately · ")+name) {
                            guard !app.isTerminated else { listApps();return }
                            focus.choose(target.pid,name:name,expectedBirth:target.birth)
                        }.disabled(history.start != nil || focus.running)
                            .help(t("切换观察目标，不启动或控制对方应用。","Switch targets without launching or controlling the other app."))
                    }
                }
            }
    }
    @ViewBuilder private func helperDetails(_ h:HelperDelta,_ seconds:Double) -> some View {
        VStack(alignment:.leading,spacing:4) {
            if h.included > 0 {
                Text(String(format:t("其中 %d 个辅助进程占用 CPU %.1f%%，内存 %.1f MiB，读 / 写 %.2f / %.2f MiB/s",
                                     "%d helpers contributed %.1f%% CPU, %.1f MiB memory, %.2f / %.2f MiB/s read / write"),
                            h.included,h.cpu,h.memory,h.read/seconds,h.written/seconds))
                    .monospacedDigit()
            } else {
                Text(t("本次只计入主进程。","Only the main process contributed to this reading."))
            }
            if h.partial {
                Label(t("部分进程刚启动、已退出或无法核对。只计入连续读到的进程，本次记录不作优化对比。",
                        "Some processes started, exited or could not be verified. Only matched readings count. This recording cannot support a comparison."),
                      systemImage:"exclamationmark.circle").foregroundStyle(.orange)
            } else if h.included == 0 {
                Text(t("未发现同一应用包内的辅助进程。","No eligible helpers found inside the application bundle."))
            }
            if let s=h.service {
                if history.start == nil {
                    let n=focus.settledServices()
                    if n==AppFocus.settledIntervals {
                        Label(t("同组服务连续稳定，可以在当前页面或项目开始录制。",
                                "Services are steady. Start recording on this page or project."),
                              systemImage:"checkmark.circle").foregroundStyle(.green)
                    } else if s.partial || s.count>0 {
                        Label(String(format:t("请先打开目标页面或项目，保持不变。服务稳定 %d/%d 次。",
                                              "Open the page or project and keep it open. Stable service intervals %d/%d."),
                                     n,AppFocus.settledIntervals),systemImage:"hourglass").foregroundStyle(.orange)
                    }
                } else if let issue=focus.summary?.serviceChanges?.note(lang) {
                    Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
                Label(ServiceDelta.note(lang,peak:s.count,web:s.web,cpu:s.partial ? nil:s.cpu,seconds:nil,missing:s.partial ? 1:0),
                      systemImage:"square.stack.3d.up")
            }
            launchDetails(h.direct,seconds,relayed:false)
            launchDetails(h.indirect,seconds,relayed:true)
            if h.outside > 0 {
                Text(t("已排除在应用包外运行的子进程。","Children running outside this app bundle were excluded."))
            }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private var live:some View {
        if focus.ended {
            Label(t("应用已退出或不再可读。保留已采集数据，重新打开后请重新选择。","App closed or inaccessible. Recorded data is retained. Reselect after launch."),systemImage:"pause.circle").foregroundStyle(.orange)
        } else if focus.unavailable {
            Text(t("应用读数不可用。请检查选择或稍后再试。","App counters unavailable. Check the selection or retry.")).foregroundStyle(.orange)
        } else if focus.target != nil {
            if history.paused {
                Text(t("采样已暂停","Sampling paused")).foregroundStyle(.secondary)
            } else if let last = focus.livePoint, abs(last.id.timeIntervalSinceNow) < 2.5 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], alignment: .leading, spacing: 12) {
                    tile(last.helpers == nil ? t("主进程 CPU","Process CPU") : t("合计 CPU","Total CPU"),String(format:"%.1f%%",last.cpu))
                    tile(t("物理内存占用","Memory footprint"),String(format:"%.1f MiB",last.memory))
                    tile(t("磁盘读取","Disk read"),String(format:"%.2f MiB/s",last.read/last.seconds))
                    tile(t("磁盘写入","Disk write"),String(format:"%.2f MiB/s",last.written/last.seconds))
                }
                if engineeringMode {
                    Label(last.billedSeconds == nil
                          ? t("别的进程代办 CPU 本次缺测。","Billed CPU unavailable in this interval.")
                          : String(format:t("别的进程代办 CPU %@，最近 60 秒有效采样累计 %@。单独列出，不并入上面的 CPU。",
                                            "CPU billed from other processes %@, %@ measured over the last 60 s. Excluded from totals."),
                                   AppBilling.percent(last.billed),AppBilling.duration(focus.billedSeconds(before:last.id),lang)),systemImage:"arrow.turn.down.left")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .help(t("系统按发起方记录的处理器时间，包括系统服务替它做的工作。不能分到单个请求或单个服务，未传递记账凭证的调用不计，可能与同包辅助进程重叠。",
                                "CPU the system records against the requester, including work by system services. Not split per request or service. Calls that pass no billing voucher are missed, and bundled helpers may overlap."))
                    if let helpers = last.helpers { helperDetails(helpers,last.seconds) }
                    if history.start != nil && focus.scope == .mainOnly {
                        RequestImport(lang:lang,focus:focus).id(history.start)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Picker(t("进程曲线","Process chart"),selection:$metric) {
                        ForEach(metrics.indices,id:\.self) { i in Text(metrics[i]).tag(i) }
                    }.pickerStyle(.segmented).frame(maxWidth: 365)
                    Text(t("最近 60 秒","Last 60 seconds") + " · " + ["%","MiB","MiB/s"][metric])
                        .font(.caption).foregroundStyle(.secondary)
                }
                Chart(focus.samples) { item in
                    LineMark(x:.value(t("时间","Time"),item.id),
                             y:.value(metrics[metric],unit(item)),
                             series:.value("segment",item.section))
                        .foregroundStyle(Color.teal)
                    PointMark(x:.value(t("时间","Time"),item.id),y:.value(metrics[metric],unit(item)))
                        .symbolSize(8).foregroundStyle(Color.teal)
                }
                .chartXScale(domain:last.id.addingTimeInterval(-60)...last.id)
                .chartYScale(domain:0...max(1,(focus.samples.map(unit).max() ?? 0)*1.1))
                .chartXAxis(.hidden).frame(height:88)
            } else { Text(t("等待两次连续采样…","Waiting for two consecutive readings…")).foregroundStyle(.secondary) }
            if engineeringMode {
                Text(focus.scope == .mainOnly ?
                       t("100% 表示占满一个逻辑核。浏览器、剪辑软件常把任务交给辅助进程，可切换范围查看。只保存数值摘要。",
                         "100% equals one logical CPU. Browsers and editors often use helpers. Switch scope to include them. Only numeric summaries are saved.") :
                       t("100% 表示占满一个逻辑核。合计主进程和同一应用包内可核对的子进程，不含独立系统服务。内存为各进程占用之和。只保存数值摘要。",
                         "100% equals one logical CPU. Totals include verified children in this app bundle. Separate system services are excluded. Memory sums process footprints. Only numeric summaries are saved."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    @ViewBuilder private var inspection:some View {
        if let when = focus.scanDate {
            Divider()
            DisclosureGroup(isExpanded:$expanded) {
                if lang == focus.language {
                    ForEach(focus.findings) { row in
                        HStack {
                            Image(systemName:row.value == nil ? "questionmark.circle" : row.attention ? "exclamationmark.triangle" : "circle.fill")
                                .foregroundStyle(row.attention ? Color.orange : Color.secondary).font(.caption)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                Text(row.value ?? t("未读到","Unavailable")).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if row.page != .performance, SectionTab.visible(engineering: engineeringMode).contains(row.page), let navigate {
                                Button(row.page.name(lang)) { navigate(row.page) }.controlSize(.small)
                            }
                        }.padding(.top,3)
                    }
                } else { Text(t("语言已切换，请重新巡检。","Language changed. Run another inspection.")) }
                if focus.stopped {
                    Text(focus.policy?.mode == .stopped ?
                         t("内存或温控压力过高，已停止发起检查。","Critical memory or thermal pressure stopped admission.") :
                         t("已取消，仅保留已完成的检查。","Cancelled. Partial results only.")).foregroundStyle(.orange)
                }
                if !focus.widths.isEmpty {
                    Text(t("各轮同时发起的检查数  ","Concurrent checks per round  ") + focus.widths.map(String.init).joined(separator:" → "))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                }
            } label: {
                Text((focus.scanKind?.name(lang) ?? "")+" · "+when.formatted(date:.omitted,time:.standard)+" · \(focus.findings.count)/\(InspectionJob.allCases.count)")
                    .monospacedDigit()
            }
        }
    }
    @ViewBuilder var body:some View {
        if showsAppFilter || focus.target != nil {
            details
        }
    }
    private var details:some View {
        Card(title:t("按应用观察","App activity"),
             subtitle:!showsAppFilter ?
                t("查看所选应用的 CPU、内存与磁盘读写。",
                  "CPU, memory and disk activity for the selected app.") :
             engineeringMode ?
                t("查看此页或录制时跟踪所选应用。",
                  "Track an app while viewing this page or recording.") :
                t("实时查看单个应用的 CPU、内存与磁盘占用。",
                  "Live CPU, memory and disk usage for one running app."),
             icon:"app.connected.to.app.below.fill",tint:.teal) {
            if showsAppFilter { selection } else { inspectionControl }
            if history.workload == .compiling && !buildNotice.isEmpty {
                Text(buildNotice).font(.caption).foregroundStyle(.secondary)
            }
            if focus.tracksBuild || (history.workload == .compiling && !builds.isEmpty) {
                Text(t("请按 PID 核实正在编译的进程。查询命令也可能出现。工具不读取参数或工程名，嵌套的 xcodebuild 需单独选择。",
                       "Check the PID of your build. Queries can appear too. Arguments and project names are not read. Select nested xcodebuild processes separately."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if history.workload == .browser, focus.target != nil, !focus.ended {
                let original = history.records.first(where:{ $0.id == history.retest?.baseline })?.appUsage
                let expected = original.flatMap { $0.windowSamples?.steady($0.samples) }
                let changed = focus.windowInterrupted
                Label(AppWindowKind.guidance(focus.previewWindow,baseline:expected,changed:changed,lang:lang),
                      systemImage:"macwindow").font(.callout)
                    .foregroundStyle(changed || focus.previewWindow != .ordinary || (expected != nil && expected != focus.previewWindow) ? Color.orange : Color.secondary)
                    .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("xe.browser.window")
            }
            if engineeringMode {
                scopePicker
                if let target=focus.target,!focus.ended {
                    DisclosureGroup(t("核对跨次记录和已运行的应用","Match runs and check an existing connection")) {
                        VStack(alignment:.leading,spacing:7) {
                            Toggle(t("为新基准保存本组专用的程序校验值","Save an app check for each new series"),isOn:$focus.checkSeries)
                            Text(t("只在本机保留，随历史清除。重开后请重新选择同一程序并确认任务。更新或换副本请新建基准。",
                                   "Local only. Clear history to remove. Reselect the same program after reopening and verify the task. Start fresh after updates or copies."))
                            Menu {
                                Button(t("不查对方","No peer")) { focus.selectPeer(nil) }
                                ForEach(apps.filter { $0.processIdentifier != target.id },id:\.processIdentifier) { app in
                                    Button(app.localizedName ?? "—") {
                                        if !app.isTerminated { focus.selectPeer(app.processIdentifier,name:app.localizedName ?? "—") }
                                    }
                                }
                            } label: {
                                Label(focus.peer?.name ?? t("选择另一运行中的应用","Select another running app"),systemImage:"link")
                            }.frame(maxWidth:270)
                            if focus.peer != nil {
                                if !focus.checkSeries {
                                    Text(t("新基准如需比较连接，请先打开程序校验。看到直连后再开始记录。","To compare links, enable app checks before a new baseline. Start recording once connected.")).foregroundStyle(.orange)
                                }
                                Text(focus.pair.note(lang)).monospacedDigit()
                                Text(t("仅检查两个主进程间的本机 Unix 流连接。系统代发、短连接或辅助进程可能看不到。请勿据此排除委托。",
                                       "Checks local Unix streams between the two main processes. Brokered requests, short connections and helpers may be missed."))
                            }
                        }.font(.callout).fixedSize(horizontal:false,vertical:true)
                            .disabled(history.start != nil || focus.running).padding(.vertical,5)
                    }
                }
                if focus.scope.services {
                    Toggle(t("再跟踪一层外部启动","Follow one more external launch"),
                           isOn:Binding(get:{ focus.scope == .withRelays },set:{ _ = focus.setScope($0 ? .withRelays : .withServices) }))
                        .disabled(history.start != nil || focus.running)
                    if focus.scope == .withRelays {
                        Text(t("仅核对发起方 → 外部程序 → 接收方。无法判断已运行应用间的单次请求。复测请使用相同的程序与设置。",
                               "Checks app → external process → receiver. Requests between existing apps are unknown. Retest with the same programs and settings."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Text(t("分开查看直接启动的包外进程和本用户同组的系统服务。启动关系不证明独占任务。两类用量都不计入应用，只保存汇总数值。",
                           "Separates direct external launches from same-group services for this user. Launches cannot prove exclusive work. Both are excluded from the app total. Only summaries are saved."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            live
            if engineeringMode { inspection }
        }.onAppear {
            listApps()
            if history.workload == .compiling {listBuilds()}
            focus.preview(history.workload == .browser)
            focus.visibility(true)
        }
        .onChange(of:history.workload) { _,kind in
            buildNotice=""
            if kind == .compiling { listBuilds() } else { builds=[] }
            focus.preview(kind == .browser)
        }
        .onDisappear { builds=[];focus.visibility(false) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didLaunchApplicationNotification)) { _ in listApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didTerminateApplicationNotification)) { _ in listApps() }
    }
}
