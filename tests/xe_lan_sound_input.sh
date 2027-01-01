#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d /private/tmp/xe-lan-sound.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
cat > "$work/main.swift" <<'SWIFT'
import AVFoundation
import CoreAudio
import os

func test(_ rate: Double, interleaved: Bool, silent: Bool) throws {
    let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                               channels: 2, interleaved: interleaved)!
    let frames = Int(rate / 100)
    let samples = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096)!
    samples.frameLength = UInt32(frames)
    for channel in 0..<2 {
        for frame in 0..<frames {
            samples.floatChannelData![channel][frame * samples.stride] = silent ? 0 : (channel == 0 ? 0.5 : -0.5)
        }
    }
    let host = mach_absolute_time()
    let done = DispatchSemaphore(value: 0)
    let capture = try LanSoundCapture(format: source.streamDescription.pointee) { timestamp, data in
        precondition(timestamp == AudioConvertHostTimeToNanos(host) / 1000)
        precondition(data.count % 4 == 0 && (400...480).contains(data.count / 4))
        let middle = data.count / 8 * 4
        let expected: [UInt8] = silent ? [0,0,0,0] : [0,64,0,192]
        precondition(Array(data[middle..<middle+4]) == expected)
        done.signal()
    }
    capture.receive(samples.audioBufferList, host: host)
    precondition(done.wait(timeout: .now() + 2) == .success)
}
try test(48000, interleaved: true, silent: false)
try test(44100, interleaved: false, silent: false)
try test(48000, interleaved: false, silent: true)
let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
samples.frameLength = 512
let entered = DispatchSemaphore(value: 0)
let release = DispatchSemaphore(value: 0)
let base = mach_absolute_time()
func tick(_ frame: Int, rate: Int = 48000) -> UInt64 {
    base + AudioConvertNanosToHostTime(UInt64(frame) * 1_000_000_000 / UInt64(rate))
}
let baseUS = AudioConvertHostTimeToNanos(base) / 1000
let serial = OSAllocatedUnfairLock(initialState: 0)
let capture = try LanSoundCapture(format: format.streamDescription.pointee) { stamp, bytes in
    serial.withLock { index in
        precondition(stamp == baseUS + UInt64(index * 512) * 1000 / 48)
        precondition(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int16.self) } == Int16(index * 4096))
        index += 1
    }
    entered.signal()
    precondition(release.wait(timeout: .now() + 2) == .success)
}
// Hold the consumer. Four preallocated slots must preserve order and own
// their samples even as the IO thread overwrites its original buffer.
for index in 0..<5 {
    for channel in 0..<2 {
        samples.floatChannelData![channel].update(repeating: Float(index) / 8, count: 512)
    }
    capture.receive(samples.audioBufferList, host: tick(index * 512), sample: Double(index * 512))
    if index == 0 { precondition(entered.wait(timeout: .now() + 2) == .success) }
}
for _ in 0..<4 { release.signal() }
for _ in 0..<3 { precondition(entered.wait(timeout: .now() + 2) == .success) }
precondition(entered.wait(timeout: .now() + 0.1) == .timedOut)

// Fractional resampling must carry its actual frame count between callbacks.
let cd = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
let cdBuffer = AVAudioPCMBuffer(pcmFormat: cd, frameCapacity: 441)!
cdBuffer.frameLength = 441
for channel in 0..<2 { cdBuffer.floatChannelData![channel].update(repeating: 0, count: 441) }
let count = OSAllocatedUnfairLock(initialState: 0)
let converted = DispatchSemaphore(value: 0)
let resampler = try LanSoundCapture(format: cd.streamDescription.pointee) { stamp, data in
    count.withLock { frames in
        precondition(stamp == baseUS + UInt64(frames) * 1000 / 48)
        frames += data.count / 4
    }
    converted.signal()
}
for i in 0..<100 {
    resampler.receive(cdBuffer.audioBufferList, host: tick(i * 441, rate: 44100), sample: Double(i * 441))
    precondition(converted.wait(timeout: .now() + 2) == .success)
}
let total = count.withLock { $0 }
precondition((47920...48000).contains(total))
print("44.1 kHz, 100 callbacks, continuous 48 kHz frames:", total)

// Two short callbacks share a packet. A missing block starts a new timeline.
let short = DispatchSemaphore(value: 0)
let seen = OSAllocatedUnfairLock(initialState: [UInt64]())
let small = try LanSoundCapture(format: format.streamDescription.pointee) { stamp, data in
    precondition(data.count == 256 * 4)
    seen.withLock { $0.append(stamp) }
    short.signal()
}
samples.frameLength = 128
for start in [0, 1024] {
    for frame in [start, start + 128] {
        small.receive(samples.audioBufferList, host: tick(frame), sample: Double(frame))
    }
    precondition(short.wait(timeout: .now() + 2) == .success)
}
precondition(seen.withLock { $0 } == [baseUS, AudioConvertHostTimeToNanos(tick(1024)) / 1000])
// With no host timestamp the first frame predates callback entry by a block.
let fallback = OSAllocatedUnfairLock(initialState: UInt64(0))
let estimated = try LanSoundCapture(format: format.streamDescription.pointee) { stamp, _ in
    fallback.withLock { $0 = stamp }
    short.signal()
}
samples.frameLength = 480
let before = AudioConvertHostTimeToNanos(mach_absolute_time()) / 1000
estimated.receive(samples.audioBufferList, host: 0)
let after = AudioConvertHostTimeToNanos(mach_absolute_time()) / 1000
precondition(short.wait(timeout: .now() + 2) == .success)
precondition((before - 1...after + 1).contains(fallback.withLock { $0 } + 10_000))

// A 250 ms input buffer must not disappear at the 100 ms wire limit.
let slow = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 2)!
let block = AVAudioPCMBuffer(pcmFormat: slow, frameCapacity: 2000)!
block.frameLength = 2000
for channel in 0..<2 { block.floatChannelData![channel].update(repeating: 0, count: 2000) }
let start = mach_absolute_time()
let origin = AudioConvertHostTimeToNanos(start) / 1000
let packets = DispatchSemaphore(value: 0)
let received = OSAllocatedUnfairLock(initialState: 0)
let parts = try LanSoundCapture(format: slow.streamDescription.pointee) { timestamp, bytes in
    let elapsed = timestamp - origin
    precondition((4...19_200).contains(bytes.count) && bytes.count.isMultiple(of: 4))
    received.withLock { frames in
        precondition(elapsed == UInt64(frames) * 1000 / 48)
        frames += bytes.count / 4
    }
    precondition(bytes.allSatisfy { $0 == 0 })
    packets.signal()
}
parts.markStarted()
precondition(!parts.stalled(at: .now + .seconds(4)))
precondition(parts.stalled(at: .now + .seconds(8)))
parts.receive(block.audioBufferList, host: start)
// The converter may retain part of this buffer for its next call.
for _ in 0..<2 { precondition(packets.wait(timeout: .now() + 2) == .success) }
precondition(received.withLock { $0 > 4800 })
precondition(!parts.stalled(at: .now))
precondition(parts.stalled(at: .now + .seconds(3)))
parts.cancel()
precondition(!parts.stalled(at: .now + .seconds(30)))
let cancelled = try LanSoundCapture(format: slow.streamDescription.pointee) { _, _ in
    preconditionFailure("delivery after cancellation")
}
cancelled.cancel()
cancelled.receive(block.audioBufferList, host: start)
Thread.sleep(forTimeInterval: 0.1)
print("PASS · LAN audio PCM, resampling, silence, packet timing, stall and cancellation")
SWIFT
for arch in x86_64 arm64; do
    xcrun swiftc -target "$arch-apple-macos14.0" -swift-version 6 -warnings-as-errors \
        -strict-concurrency=complete tools/XeControl/LanSoundInput.swift "$work/main.swift" -o "$work/test-$arch"
done
"$work/test-$(uname -m)"
