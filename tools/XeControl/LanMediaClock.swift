import CoreMedia
import Foundation

enum LanSoundMode: UInt8 { case local, remote, both }

// Compare host clocks using low-latency round trips. Both streams share
// one playback timeline, even when their packets arrive out of order.
struct LanMediaClock {
    // A HiDPI desktop's logical bounds can discard three quarters of its
    // pixels. Cap mirror traffic and avoid upscaling 1× or virtual screens.
    static func captureSize(width:Int,height:Int,pixels:Int,lines:Int,mirror:Bool) -> (width:Int,height:Int) {
        let original = (width & ~1,height & ~1)
        guard mirror, width > 0, height > 0, pixels > width, lines > height else { return original }
        let scale = min(1.5, Double(pixels)/Double(width), Double(lines)/Double(height),
                        2880/Double(max(width,height)), 1920/Double(min(width,height)))
        guard scale > 1 else { return original }
        return (Int(Double(width)*scale) & ~1,Int(Double(height)*scale) & ~1)
    }

    static var now: UInt64 {
        UInt64(CMClockGetTime(CMClockGetHostTimeClock()).convertScale(1_000_000, method: .default).value)
    }
    static func bytes(_ us: UInt64) -> Data {
        withUnsafeBytes(of: us.bigEndian) { Data($0) }
    }
    static func stamp(_ data: Data) -> UInt64? {
        guard data.count >= 8 else { return nil }
        let value = data.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        // Leave room for offset and latency math even on malformed input.
        return value < UInt64.max / 4 ? value : nil
    }

    private var samples = [(rtt: UInt64, offset: Int64)]()
    private(set) var ready = false
    private(set) var offset: Int64?
    private(set) var delay: Int64 = 100_000
    private var audioAges = [Int64]()
    private var videoAges = [Int64]()
    private var videoLate = 0
    private var desiredDelay: Int64 = 100_000
    // Map sender timestamps to receiver deadlines. Keep enough knots for
    // the entire accepted age range (-100...500 ms), including clock slew.
    private var timeline = [(stamp: Int64, shift: Int64)]()
    private var lastAudio: Int64?
    private var lastVideo: Int64?
    private var lastSync: UInt64?
    private var newAudio = 0
    private var newVideo = 0
    private var rebufferAt: Int64?
    private var rebufferDelay: Int64?
    private var rebuffers = 0

    // Use feedback from the actual player. Once consecutive PCM blocks
    // have expired, gradual slew alone can leave the next ten seconds full
    // of holes. Refill once at a new timestamp, never rewrite old deadlines.
    mutating func missedAudio(count: Int) {
        guard count >= 2, let tick = lastAudio, !audioAges.isEmpty,
              rebufferAt.map({ tick - $0 >= 1_500_000 }) ?? true else { return }
        let fill = min(204_000, percentile(Array(audioAges.suffix(32)), 98) + 36_000)
        guard fill >= delay + 18_000 else { return }
        rebufferAt = tick
        rebufferDelay = fill
    }

    mutating func sync(sent: UInt64, remote: UInt64, now: UInt64, minimumSamples: Int = 5) -> Bool {
        guard sent <= now, now - sent < 500_000, now < UInt64.max / 4,
              remote < UInt64.max / 4 else { return false }
        let rtt = now - sent
        samples.append((rtt, Int64(sent + rtt / 2) - Int64(remote)))
        if samples.count > 36 { samples.removeFirst() }
        let fastest = samples.sorted { $0.rtt < $1.rtt }.prefix(3)
        let best = fastest.first!
        // Three similarly fast replies can reject a single asymmetric trip.
        let peers = fastest.filter { $0.rtt <= best.rtt + 4_000 }
        let estimate = peers.count == 3 ? peers.map(\.offset).sorted()[1] : best.offset
        // Initial packets often sit behind a full-screen key frame. Don't
        // lock in an asymmetric 100 ms trip and then spend a minute
        // correcting it. Bound the extra startup wait on a slow link.
        if let offset, ready {
            let elapsed = now - min(now, lastSync ?? now)
            let limit = Int64(min(300, elapsed / 1000))
            self.offset = offset + min(limit, max(-limit, estimate - offset))
        } else {
            ready = samples.count >= minimumSamples && (best.rtt <= 16_000 || samples.count >= 20)
            offset = estimate
            delay = min(160_000, 78_000 + Int64(best.rtt / 2))
            desiredDelay = delay
        }
        lastSync = max(lastSync ?? now, now)
        return true
    }

    // During the route handshake several probes can be waiting behind a
    // key frame or a radio stall. Prime both timelines before the first PCM
    // block, ignoring a single isolated outlier on an otherwise fast link.
    mutating func preparePlayback() {
        guard timeline.isEmpty, samples.count >= 5 else { return }
        let trips = samples.map(\.rtt).sorted()
        let spread = Int64(trips[trips.count - 2] - trips[0])
        delay = max(delay,min(150_000,65_000 + spread))
        desiredDelay = delay
    }

    mutating func target(_ stamp: UInt64, audio: Bool, now: UInt64) -> UInt64? {
        guard let offset, stamp < UInt64.max / 4, now < UInt64.max / 4 else { return nil }
        let source = Int64(stamp) + offset
        let age = Int64(now) - source
        guard age >= -100_000, age <= 500_000 else { return nil }
        let tick = Int64(stamp)
        if audio && tick > (lastAudio ?? -1) {
            if lastAudio.map({ tick - $0 > 500_000 }) ?? true {
                audioAges.removeAll(keepingCapacity: true)
                // An already queued first block is a better startup estimate
                // than a fast ping. Never jump after publishing a deadline.
                if timeline.isEmpty {
                    delay = max(delay, min(204_000, age + 29_000))
                    desiredDelay = delay
                }
                newAudio = 0
            }
            lastAudio = tick
            audioAges.append(age)
            if audioAges.count > 96 { audioAges.removeFirst() }
            newAudio += 1
            if newAudio >= 8 {
                desiredDelay = min(204_000, max(65_000, percentile(Array(audioAges.suffix(64)), 98) + 29_000))
                newAudio = 0
            }
        } else if !audio && tick > (lastVideo ?? -1) {
            lastVideo = tick
            videoAges.append(age)
            if videoAges.count > 128 { videoAges.removeFirst(64) }
            newVideo += 1
            if newVideo >= 16 {
                // A late keyframe on the picture connection must not slow
                // down healthy PCM. Fall back to video when audio stops.
                if lastAudio.map({ tick - $0 > 500_000 }) ?? true {
                    audioAges.removeAll(keepingCapacity: true)
                    desiredDelay = min(204_000, max(65_000, percentile(videoAges, 90) + 12_000))
                }
                newVideo = 0
            }
        }
        let deadline = mapDeadline(tick, offset: offset)
        if !audio && now > deadline { videoLate += 1 }
        return deadline
    }

    private mutating func mapDeadline(_ tick: Int64, offset: Int64) -> UInt64 {
        if let last = timeline.last {
            if tick <= last.stamp {
                // Late packets use the segment already played by the other
                // stream, even if a pong has since changed the clock offset.
                guard let i = timeline.lastIndex(where: { $0.stamp <= tick }) else {
                    return UInt64(max(0, tick + timeline[0].shift))
                }
                let a = timeline[i]
                if tick == a.stamp { return UInt64(max(0, tick + a.shift)) }
                let b = timeline[i + 1]
                let correction = (b.shift - a.shift) * (tick - a.stamp) / (b.stamp - a.stamp)
                return UInt64(max(0, tick + a.shift + correction))
            }
            // Bound offset and buffer correction together. A pong must not
            // spend a second rate budget on top of the queue's resampling.
            if let fill = rebufferDelay {
                rebufferDelay = nil
                if tick - last.stamp > 1 { timeline.append((tick - 1, last.shift)) }
                delay = fill
                desiredDelay = fill
                rebuffers += 1
            } else {
                let elapsed = min(100_000, tick - last.stamp)
                let error = offset + desiredDelay - last.shift
                let change = min(elapsed / 125, max(-elapsed / 200, error))
                delay = last.shift + change - offset
            }
            while timeline.count > 1 && tick - timeline[1].stamp > 650_000 {
                timeline.removeFirst()
            }
        }
        timeline.append((tick, offset + delay))
        return UInt64(max(0, tick + offset + delay))
    }

    private func percentile(_ a: [Int64], _ p: Int) -> Int64 {
        a.isEmpty ? 0 : a.sorted()[(a.count - 1) * p / 100]
    }
    var report: String {
        "delayUS=\(delay) rttUS=\(samples.map(\.rtt).min() ?? 0) audioP50US=\(percentile(audioAges,50)) audioP95US=\(percentile(audioAges,95)) videoP50US=\(percentile(videoAges,50)) videoP95US=\(percentile(videoAges,95)) lateVideo=\(videoLate) rebuffers=\(rebuffers)"
    }
}
