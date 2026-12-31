import AVFoundation
import os

// The producer owns packet storage. The render thread only reads it and
// advances indices, leaving reclamation to the next producer write.
final class LanSoundQueue: Sendable {
    private struct Packet {
        var pcm = Data()
        var start: Int64 = 0
        var offset = 0
        var target: Int64 = 0
        var length = 0
    }

    private struct State {
        var packets = [Packet](repeating: Packet(), count: 32)
        var read = 0
        var count = 0
        var end: Int64 = 0
        var renderEnd: Int64 = 0
        var sampleEnd: Double?
        var lastRenderUS: Int64?
        var lastPacketUS: Int64?
        var totals = Totals()
    }

    private struct Totals {
        var gapFrames = 0
        var reanchored = 0
        var invalid = 0
        var expiredFrames = 0
        var frames = 0
        var nonSilent = 0
        var drops = 0
        var skewUS = 0
        var maxSkewUS = 0
        var lastSignal: Int64 = 0
        var pulseUS: Int64 = 0
        var expired = 0
        var skippedFrames = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let timingProbe = UserDefaults.standard.bool(forKey:"xe.lan.pulse")
    var pulseUS: Int64 { state.withLock { $0.totals.pulseUS } }
    private let latencyUS: Int64

    init(latencyUS: Int64) {
        self.latencyUS = latencyUS
    }

    func enqueue(_ pcm: Data, at hostUS: UInt64, nowUS: Int64) -> Bool {
        state.withLock { s in
            guard !pcm.isEmpty, pcm.count <= 4800 * 4, pcm.count.isMultiple(of: 4),
                  let target = Int64(exactly: hostUS), target <= nowUS + 250_000 else {
                s.totals.drops += 1
                s.totals.invalid += 1
                return false
            }
            guard target + Int64(pcm.count / 4) * 1000 / 48 > nowUS + latencyUS else {
                s.totals.expiredFrames += pcm.count / 4
                s.totals.drops += 1
                s.totals.expired += 1
                return false
            }
            let start = (target * 48 + 500) / 1000
            let length = Int64(pcm.count / 4)
            if s.count > 0 && start + 4800 < s.end {
                // A clock correction moved the stream back by over 100 ms.
                s.totals.drops += s.count
                s.count = 0
                s.end = 0
            }
            guard start + length > s.end, s.count < s.packets.count else {
                s.totals.drops += 1
                return false
            }
            // Follow small buffer/clock corrections by stretching or
            // shortening a block by at most 1%. Inserting a few ms of zeros
            // each time the buffer grows creates an audible click.
            let delta = start - s.end
            let continuous = s.end > 0 && abs(delta) <= (length >= 100 ? 480 : 96)
            var aligned = continuous ? s.end : start
            // After starvation, the device already consumed the gap. Resume
            // at its next frame and recover via the same bounded rate change.
            // Never move a whole stale packet into the future.
            if s.count == 0, length >= 100, aligned < s.renderEnd,
               abs(start - s.renderEnd) <= min(480, length / 2) {
                aligned = s.renderEnd
                s.totals.reanchored += 1
            }
            let limit = length / 100
            let error = start - aligned
            let correction = abs(error) > 2 ? min(limit,max(-limit,error)) : 0
            let index = (s.read + s.count) % s.packets.count
            let overlap = Int(max(0, s.end - aligned))
            if overlap > 0 {
                s.totals.drops += 1
                s.totals.skippedFrames += overlap
            }
            s.packets[index] = Packet(pcm: pcm, start: aligned, offset: overlap,
                                      target: start, length: Int(length + correction))
            s.end = aligned + length + correction
            s.count += 1
            s.lastPacketUS = nowUS
            return true
        }
    }

    func render(hostUS: Int64, left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>,
                sampleTime: Double? = nil) {
        left.update(repeating: 0)
        right.update(repeating: 0)
        let measured = ((hostUS + latencyUS) * 48 + 500) / 1000
        // The callback owns both buffers for this synchronous, nonescaping access.
        state.withLockIfAvailableUnchecked { s in
            s.lastRenderUS = hostUS
            // Trust contiguous device samples through up to 2 ms of host
            // jitter. A sample jump or larger drift must resync to host time.
            let contiguous = sampleTime != nil && sampleTime == s.sampleEnd
            s.sampleEnd = sampleTime.map { $0 + Double(left.count) }
            let first = abs(s.renderEnd - measured) <= (contiguous ? 96 : 1) ? s.renderEnd : measured
            if s.totals.frames > 0 { s.totals.gapFrames += Int(max(0, first - s.renderEnd)) }
            s.renderEnd = first + Int64(left.count)
            var cursor = 0
            while cursor < left.count && s.count > 0 {
                let packet = s.packets[s.read]
                let length = packet.length
                let position = first + Int64(cursor)
                let next = packet.start + Int64(packet.offset)
                if next >= first + Int64(left.count) { break }
                let skip = Int(max(0, position - next))
                let offset = min(length, packet.offset + skip)
                let gap = Int(max(0, next - position))
                if s.totals.frames > 0 { s.totals.gapFrames += gap }
                cursor += gap
                let n = min(length - offset, left.count - cursor)
                if skip > 0 { s.totals.drops += 1; s.totals.skippedFrames += offset - packet.offset }
                if n > 0 {
                    s.totals.skewUS = Int((first + Int64(cursor) - packet.target - Int64(offset)) * 1000 / 48)
                    s.totals.maxSkewUS = max(s.totals.maxSkewUS, abs(s.totals.skewUS))
                    packet.pcm.withUnsafeBytes { bytes in
                        for i in 0..<n {
                            let input = bytes.count / 4
                            let position = (offset + i) * input
                            let base = (position / length) * 4
                            let next = min(base + 4,bytes.count - 4)
                            let fraction = Float(position % length) / Float(length)
                            let a = Float(bytes.loadUnaligned(fromByteOffset:base,as:Int16.self))
                            let b = Float(bytes.loadUnaligned(fromByteOffset:base+2,as:Int16.self))
                            let c = Float(bytes.loadUnaligned(fromByteOffset:next,as:Int16.self))
                            let d = Float(bytes.loadUnaligned(fromByteOffset:next+2,as:Int16.self))
                            left[cursor + i] = (a + (c-a)*fraction) / 32768
                            right[cursor + i] = (b + (d-b)*fraction) / 32768
                            if a != 0 || b != 0 { s.totals.nonSilent += 1 }
                            if timingProbe && abs(a) > 60 {
                                let point = first + Int64(cursor+i)
                                if point > s.totals.lastSignal + 12_000 { s.totals.pulseUS = point * 1000 / 48 }
                                s.totals.lastSignal = point
                            }
                        }
                    }
                    s.totals.frames += n
                    cursor += n
                }
                if offset + n == length {
                    s.read = (s.read + 1) % s.packets.count
                    s.count -= 1
                } else {
                    s.packets[s.read].offset = offset + n
                }
            }
            if s.totals.frames > 0 { s.totals.gapFrames += left.count - cursor }
        }
    }

    // The player opens before clock sync and tap permission. Once streaming,
    // missing PCM or a stalled device must release the sender's local mute.
    func stalled(startUS: Int64, nowUS: Int64) -> Bool {
        state.withLock { s in
            if nowUS - (s.lastRenderUS ?? startUS) >= 3_000_000 { return true }
            if let last = s.lastPacketUS { return nowUS - last >= 3_000_000 }
            return nowUS - startUS >= 12_000_000
        }
    }

    var report: String {
        // Formatting strings must never hold the callback's try-lock.
        let s = state.withLock { $0.totals }
        return "frames=\(s.frames) nonSilent=\(s.nonSilent) drops=\(s.drops) skewUS=\(s.skewUS) maxSkewUS=\(s.maxSkewUS) latencyUS=\(latencyUS) expired=\(s.expired) skippedFrames=\(s.skippedFrames)"
            + " gapFrames=\(s.gapFrames) reanchored=\(s.reanchored) invalid=\(s.invalid) expiredFrames=\(s.expiredFrames)"
    }
}

@MainActor final class LanSoundPlayer {
    private var engine: AVAudioEngine?
    private var queue = LanSoundQueue(latencyUS: 0)

    var onFailure: (@MainActor () -> Void)?
    private var monitor: Task<Void, Never>?

    isolated deinit { stop() }

    private static var nowUS: Int64 {
        Int64(AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1_000_000)
    }

    func start() throws {
        stop()
        let engine = AVAudioEngine()
        let output = engine.outputNode
        let hardware = output.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)
        else { throw CocoaError(.featureUnsupported) }
        let queue = LanSoundQueue(latencyUS: Int64(output.presentationLatency * 1_000_000))
        let source = Self.makeSource(format: format, queue: queue)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        try engine.start()
        self.queue = queue
        self.engine = engine
        let start = Self.nowUS
        monitor = Task { [weak self, weak engine] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, let engine, self.engine === engine else { return }
                if !engine.isRunning || queue.stalled(startUS: start, nowUS: Self.nowUS) {
                    stop()
                    onFailure?()
                    return
                }
            }
        }
    }

    nonisolated static func makeSource(format: AVAudioFormat, queue: LanSoundQueue) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, count, buffers in
            let channels = UnsafeMutableAudioBufferListPointer(buffers)
            let bytes = Int(count) * MemoryLayout<Float>.stride
            guard channels.count == 2, Int(channels[0].mDataByteSize) >= bytes,
                  Int(channels[1].mDataByteSize) >= bytes,
                  let l = channels[0].mData, let r = channels[1].mData else { return kAudio_ParamError }
            let left = UnsafeMutableBufferPointer(start: l.assumingMemoryBound(to: Float.self), count: Int(count))
            let right = UnsafeMutableBufferPointer(start: r.assumingMemoryBound(to: Float.self), count: Int(count))
            let stamp = timestamp.pointee
            let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            let time = AVAudioTime.seconds(forHostTime: host)
            queue.render(hostUS: Int64(time * 1_000_000), left: left, right: right,
                         sampleTime: stamp.mFlags.contains(.sampleTimeValid) ? stamp.mSampleTime : nil)
            return noErr
        }
    }

    func enqueue(_ pcm: Data, at hostUS: UInt64) -> Bool {
        guard engine?.isRunning == true else { return false }
        return queue.enqueue(pcm, at: hostUS, nowUS: Self.nowUS)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        engine?.stop()
        engine = nil
    }

    var pulseUS: Int64 { queue.pulseUS }
    var report: String { queue.report }
}
