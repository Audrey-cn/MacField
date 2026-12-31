import Foundation
import IOKit

enum RenderIncident {
    private typealias Fields = [String: Any]
    private typealias Words = [UInt64]

    // The Intel driver publishes these counters from RAM. No MMIO or graphics client.
    private static func property(_ key: String) -> Data? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue() as? Data
    }

    static func recovering(_ pair: Data?, _ recovery: Data?) -> Bool {
        func word(_ data: Data, _ i: Int) -> UInt64 {
            data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) }
        }
        // A historical reset count is not a fault. A non-idle phase includes
        // the driver's failed state, in which it rejects new render work.
        if let pair, pair.count == 40, word(pair, 4) != 0 { return true }
        guard let recovery, recovery.count == 2064 else { return false }
        return word(recovery, 0) != word(recovery, 1)
    }

    static func recoveringNow() -> Bool {
        #if arch(x86_64)
        recovering(property("TGLGPU12PairedResetLive"), property("TGLRecoveryLive"))
        #else
        false
        #endif
    }

    // Persist only this boot's projected counters. Keep one local file, outside
    // the export bundle, so rebooting cannot erase the first-stop observation.
    static func watch(_ output: URL) -> DispatchSourceFileSystemObject? {
        #if arch(x86_64)
        guard property("TGLRecoveryLive")?.count == 2064 else { return nil }
        let fd = open("/Library/Logs/DiagnosticReports", O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let queue = DispatchQueue(label: "XeControl.render-recovery", qos: .utility)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
        let save: @Sendable () -> Void = {
            guard let data = summary(property), (try? Data(contentsOf: output)) != data else { return }
            do {
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: output, options: .atomic)
            } catch { NSLog("XeControl: unable to save render recovery summary") }
        }
        source.setCancelHandler { close(fd) }
        source.setEventHandler(handler: save)
        source.resume()
        queue.async(execute: save)
        return source
        #else
        return nil
        #endif
    }

    static func summary(_ read: (String) -> Data?) -> Data? {
        func block(_ key: String, _ size: Int) -> Words? {
            guard let data = read(key), data.count == size else { return nil }
            return data.withUnsafeBytes { bytes in
                stride(from: 0, to: size, by: 8).map {
                    UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt64.self))
                }
            }
        }
        let recovery = block("TGLRecoveryLive", 2064)
        let pair = block("TGLGPU12PairedResetLive", 40)
        let pre = block("TGLHangPreStop0", 1152)
        let history = block("TGLSubmitHistory0", 166464)
        var result: Fields = ["schema": 1]
        if let r = recovery, r[0] > 0, r[0] <= UInt32.max, r[1] <= r[0] {
            var replies: [Fields] = []
            for i in 0..<min(Int(r[0]), 16) {
                let start = 2 + 16 * i
                let q = Array(r[start..<start+16])
                guard q[0] == 123, q[1] == i + 1, q[2] > 0, q[2] <= q[3], q[15] == 1,
                      q[8] < 64, q[9] <= UInt32.max, q[10] <= UInt32.max, q[11] <= 1,
                      q[12] <= 2, q[13] <= UInt32.max, q[14] <= UInt32.max,
                      q[12] == 0 ? q[13] == 0 && q[14] == 0 : q[11] == 1 && (32..<36).contains(q[8])
                else { continue }
                var reply: Fields = ["sequence": q[1], "resetOK": q[11] == 1,
                                     "failuresBefore": q[9], "failuresAfter": q[10],
                                     "copyWait": ["none", "reached", "timeout"][Int(q[12])]]
                if q[7] != 0 { reply["slot"] = q[8] }
                if q[12] != 0 { reply["target"] = q[13]; reply["observed"] = q[14] }
                replies.append(reply)
            }
            result["recovery"] = ["calls": r[0], "returns": r[1], "replies": replies,
                                  "complete": r[0] == r[1] && r[1] == replies.count] as Fields
        }
        if let p = pair, p[4] <= 6, p[1] <= p[0], p[0] != 0 || p[3] != 0 || p[4] != 0 {
            result["pairedReset"] = ["generation": p[0], "restores": p[1], "postReads": p[2],
                                     "failures": p[3], "phase": p[4]]
        }
        guard result.count > 1 || pre?.first == 2 || (history?.first == 1 && history?[7] == 1)
        else { return nil }
        result["render"] = render(pre, history) ?? NSNull()
        return try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }

    private static func render(_ pre: Words?, _ history: Words?) -> Fields? {
        guard let p = pre, let h = history, p[0] == 2, p[1] == 0, p[2] > 0,
              p[4] != 0, p[5] != 0, p[6] != 0, p[7] == 0, p[8] == 7,
              p[10] == 0, p[11] == 0, p[48..<96] == p[96..<144],
              [p[9], p[29] & 0xffffffff, p[45] & 0xffffffff].allSatisfy({ $0 != UInt32.max && $0 & 2 != 0 }),
              h.prefix(4) == [1, 512, 256, 64], h[4] >= 5, h[5] == 0, h[7] == 1,
              p[2] <= h[6], h[6] <= p[3] else { return nil }
        let count = h[4]
        func offset(_ seq: UInt64) -> Int { 8 + 65 * (64 + Int((seq-1) % 256)) }
        for i in 0..<min(count, 256) {
            let seq = count - i, at = offset(seq)
            guard h[at] == seq, h[at+1] == 1, h[at+5] <= 2 else { return nil }
            if seq <= 64 {
                let early = 8 + 65 * Int(seq-1)
                guard h[early..<early+65] == h[at..<at+65] else { return nil }
            }
        }
        let rows = (0..<5).map { i -> Words in
            let at = offset(count - 4 + UInt64(i))
            return Array(h[at+1..<at+65])
        }
        let marker = rows[4]
        guard marker[3] == UInt32.max, marker[4] == 2, marker[1] >= p[2], marker[2] <= h[6]
        else { return nil }
        var previousEnd: UInt64 = 0, consumed: UInt64 = 0
        for q in rows {
            guard q[1] > previousEnd, q[2] >= q[1], q[5] == p[4], q[6] == p[6],
                  q[7] == marker[7], q[8] < 2, q[9] == 0, q[10] == 0, q[11] >= consumed,
                  q[12] < 12, q[14] < UInt32.max, q[14] & 2 != 0, q[15] != 0,
                  q[56] & 0xffffffff != UInt32.max, q[56] >> 32 != UInt32.max,
                  q[61] & 0xffffffff != UInt32.max
            else { return nil }
            previousEnd = q[2]; consumed = q[11]
        }
        guard rows[3][2] < p[2], rows[0][3] < rows[2][3], rows[2][3] < UInt32.max else { return nil }
        var submits: [Fields] = [], items: [Words] = []
        for i in [0, 2] {
            let a = rows[i], b = rows[i+1]
            guard a[4] == 0, b[4] == 1, a[3] == b[3], a[15] == b[15] else { return nil }
            // prepare() inspects the first pending port, not the current EL identity.
            let bank = 2 * (1 - Int(a[8])), start = 16 + 10 * bank
            let item = Array(a[start..<start+10])
            guard [0, 1, 3].allSatisfy({ item[$0] >> 47 == 0x1ffff }),
                  item[2] & 1 != 0, item[9] < 2047, item[2] >> 37 & 2047 == item[9],
                  item[4] <= UInt32.max, item[4] & 7 == 0, item[6] <= UInt32.max,
                  item[7] <= UInt32.max, item[8] <= 255 else { return nil }
            items.append(item)
            submits.append(["ordinal": a[3], "forceFlagBefore": item[8] != 0,
                            "firstItemAlsoActive": item[0] == a[16 + 20 * Int(a[8])],
                            "headChanged": (a[56] ^ b[56]) >> 32 & 0x1ffffc != 0,
                            "tailChanged": (a[56] ^ b[56]) & 0x1ffff8 != 0,
                            "consumedDelta": b[11] - a[11]])
        }
        let old = items[0], last = items[1], bank = 2 * (1 - Int(rows[2][8]))
        let s = Array(p[(48+12*bank)..<(60+12*bank)])
        let at = 16 + 10 * bank
        guard rows[3][at..<at+4] == last.prefix(4), marker[at..<at+4] == last.prefix(4),
              s.prefix(4) == [last[0], last[1], last[9], last[2]], s[4] >> 47 == 0x1ffff,
              s[5] >> 47 == 0x1ffff, s[6] < 64, s[7] == marker[at+6], s[8] == marker[at+7],
              s[9] == 0, s[10] == p[4], s[11] == p[4] else { return nil }
        var out: Fields = ["submits": submits, "sameItem": old[0] == last[0],
                           "sameObject": old[1] == last[1], "sameDescriptor": old[2] == last[2]]
        if old.prefix(4) == last.prefix(4) {
            out["sameTail"] = old[4] == last[4]
            let delta = last[6] &- old[6] & 0xffffffff
            if delta < 0x80000000 { out["retiredAdvanced"] = delta != 0 }
        }
        return out
    }
}
