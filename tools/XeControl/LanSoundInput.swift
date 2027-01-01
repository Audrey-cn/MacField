import AVFoundation
import CoreAudio
import os

@MainActor
final class LanSoundInput {
    private var tap: AudioObjectID = 0
    private var device: AudioDeviceID = 0
    private var proc: AudioDeviceIOProcID?
    private var capture: LanSoundCapture?

    var onFailure: (@MainActor () -> Void)?
    private var monitor: Task<Void, Never>?

    isolated deinit { stop() }

    func start(muteLocal: Bool, deliver: @escaping @Sendable (UInt64, Data) -> Void) throws {
        stop()
        guard #available(macOS 14.2, *) else { throw AudioFailure.unsupported }
        do {
            var pid = getpid()
            var process: AudioObjectID = 0
            try read(AudioObjectID(kAudioObjectSystemObject),
                     kAudioHardwarePropertyTranslatePIDToProcessObject, &process, &pid)
            guard process != 0 else { throw AudioFailure.unsupported }
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
            description.isPrivate = true
            description.muteBehavior = muteLocal ? .mutedWhenTapped : .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap))
            var format = AudioStreamBasicDescription()
            try read(tap, kAudioTapPropertyFormat, &format)
            let properties: [String: Any] = [
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceNameKey: "XeControl LAN",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device))
            // Drift compensation delivers the tap on the aggregate's clock.
            try read(device, kAudioDevicePropertyNominalSampleRate, &format.mSampleRate)
            let capture = try LanSoundCapture(format: format, deliver: deliver)
            self.capture = capture
            try check(AudioDeviceCreateIOProcID(device, lanSoundIO, Unmanaged.passUnretained(capture).toOpaque(), &proc))
            guard let proc else { throw AudioFailure.unsupported }
            try check(AudioDeviceStart(device, proc))
            capture.markStarted()
            monitor = Task { [weak self, weak capture] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard let self, let capture, self.capture === capture else { return }
                    if capture.stalled(at: .now) {
                        // Release mutedWhenTapped even if the peer is still pinging.
                        stop()
                        onFailure?()
                        return
                    }
                }
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        capture?.cancel()
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
            self.proc = nil
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if #available(macOS 14.2, *), tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        device = 0
        tap = 0
        capture = nil
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw AudioFailure.coreAudio(status) }
    }

    private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ value: inout T, _ pid: UnsafePointer<pid_t>? = nil) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var bytes = UInt32(MemoryLayout<T>.size)
        try withUnsafeMutablePointer(to: &value) { pointer in
            try check(AudioObjectGetPropertyData(object, &address, pid == nil ? 0 : 4, pid, &bytes, pointer))
        }
    }
}

private enum AudioFailure: Error {
    case unsupported
    case coreAudio(OSStatus)
}

private let lanSoundIO: AudioDeviceIOProc = { _, _, input, time, _, _, context in
    guard let context else { return noErr }
    let capture = Unmanaged<LanSoundCapture>.fromOpaque(context).takeUnretainedValue()
    let stamp = time.pointee
    capture.receive(input, host: stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : 0,
                    sample: stamp.mFlags.contains(.sampleTimeValid) ? stamp.mSampleTime : nil)
    return noErr
}

// The IO thread only copies into a preallocated buffer. Drop a late block
// instead of waiting for conversion or network delivery.
final class LanSoundCapture: @unchecked Sendable {
    // A system-sound tap emits silent samples too. A missing callback or
    // failed conversion, not zero amplitude, indicates a stalled tap.
    private let deadline = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: .now + .seconds(8))

    // On some Intel outputs the aggregate starts before the first playback
    // client. Give it time to start, but keep a tight bound once PCM flows.
    func markStarted() { deadline.withLock { $0 = .now + .seconds(8) } }

    func stalled(at now: ContinuousClock.Instant) -> Bool {
        deadline.withLock { $0.map { now >= $0 } ?? false }
    }
    // Single producer (device IOProc), single serial consumer. A slot stays
    // reserved until conversion finishes. No per-callback async closure.
    private final class Slot {
        let input: AVAudioPCMBuffer
        var host: UInt64 = 0
        var sample: Double?
        var discontinuous = false
        init(_ input: AVAudioPCMBuffer) { self.input = input }
    }
    private let slots: [Slot]
    private let available: DispatchSemaphore
    private let ready = DispatchSemaphore(value: 0)
    private let wake = DispatchSource.makeUserDataAddSource(
        queue: DispatchQueue(label: "XeControl.LanSound", qos: .userInitiated))
    private var dropped = false
    private var write = 0
    private var read = 0
    private let rate: Double
    private var nextSample: Double?
    private var origin: UInt64 = 0
    private var inputFrames: UInt64 = 0
    private var outputFrames: UInt64 = 0
    private var pending = Data()
    private let output: AVAudioPCMBuffer
    private let converter: AVAudioConverter
    // The macOS 26 SDK requires a Sendable input block. Only the converter
    // queue arms a slot. Repeated pulls must not resubmit the same PCM.
    private let converterInput = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private let deliver: @Sendable (UInt64, Data) -> Void

    init(format: AudioStreamBasicDescription, deliver: @escaping @Sendable (UInt64, Data) -> Void) throws {
        var format = format
        guard format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 2, format.mBytesPerFrame > 0,
              (8000...384000).contains(format.mSampleRate),
              let source = AVAudioFormat(streamDescription: &format),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                                         channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: UInt32(ceil(4096 * 48000 / format.mSampleRate)) + 256)
        else { throw AudioFailure.unsupported }
        rate = format.mSampleRate
        slots = try (0..<4).map { _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096)
            else { throw AudioFailure.unsupported }
            return Slot(buffer)
        }
        available = DispatchSemaphore(value: slots.count)
        self.output = output
        self.converter = converter
        self.deliver = deliver
        wake.setEventHandler { [weak self] in self?.drain() }
        wake.activate()
    }

    func cancel() {
        deadline.withLock { $0 = nil }
    }

    func receive(_ buffers: UnsafePointer<AudioBufferList>, host: UInt64, sample: Double? = nil) {
        guard available.wait(timeout: .now()) == .success else {
            dropped = true
            return
        }
        let slot = slots[write]
        guard copy(buffers, to: slot.input) else {
            dropped = true
            available.signal()
            return
        }
        if host == 0 {
            // At callback time the entire block has already been acquired.
            let now = mach_absolute_time()
            let ticks = AudioConvertNanosToHostTime(UInt64(Double(slot.input.frameLength) * 1e9 / rate))
            slot.host = now - min(now, ticks)
        } else {
            slot.host = host
        }
        slot.sample = sample
        slot.discontinuous = dropped
        dropped = false
        write = (write + 1) % slots.count
        ready.signal()
        wake.add(data: 1)
    }

    private func drain() {
        while ready.wait(timeout: .now()) == .success {
            let index = read
            read = (read + 1) % slots.count
            convert(index)
            available.signal()
        }
    }

    private func convert(_ index: Int) {
        guard deadline.withLock({ $0 != nil }) else { return }
        let slot = slots[index]
        let stamp = AudioConvertHostTimeToNanos(slot.host) / 1000
        let expected = origin + UInt64(Double(inputFrames) * 1e6 / rate)
        let gap = abs(Double(stamp) - Double(expected))
        let lost = if let sample = slot.sample, let nextSample { abs(sample - nextSample) > 0.5 }
                   else { gap > 2_000 }
        if inputFrames == 0 || lost || slot.discontinuous {
            if inputFrames != 0 {
                flush()
                converter.reset()
            }
            origin = stamp
            inputFrames = 0
            outputFrames = 0
        } else if gap > 2_000 && pending.isEmpty {
            // Correct accumulated clock drift without dropping SRC carryover.
            origin = stamp - min(stamp, expected - origin)
        }
        inputFrames += UInt64(slot.input.frameLength)
        nextSample = slot.sample.map { $0 + Double(slot.input.frameLength) }
        converterInput.withLock { $0 = index }
        let status = converter.convert(to: output, error: nil) { [self] _, state in
            let next = converterInput.withLock { pending in
                defer { pending = nil }
                return pending
            }
            state.pointee = next == nil ? .noDataNow : .haveData
            return next.map { slots[$0].input }
        }
        if status == .error {
            flush()
            converter.reset()
            inputFrames = 0
            return
        }
        guard output.frameLength > 0,
              let bytes = output.audioBufferList.pointee.mBuffers.mData else { return }
        // Merge sub-5 ms callbacks before handing them to the main thread.
        // Use actual converted frames, including fractional-rate carryover.
        var offset = 0
        while offset < Int(output.frameLength) {
            let count = min(4800 - pending.count / 4, Int(output.frameLength) - offset)
            pending.append(bytes.advanced(by: offset * 4).assumingMemoryBound(to: UInt8.self), count: count * 4)
            offset += count
            if pending.count >= 240 * 4 { flush() }
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let packet = pending
        pending = Data()
        let stamp = origin + outputFrames * 1000 / 48
        outputFrames += UInt64(packet.count / 4)
        let active = deadline.withLock { limit in
            guard limit != nil else { return false }
            limit = .now + .seconds(3)
            return true
        }
        if active { deliver(stamp, packet) }
    }

    private func copy(_ buffers: UnsafePointer<AudioBufferList>, to input: AVAudioPCMBuffer) -> Bool {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
        let target = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        let stride = input.format.streamDescription.pointee.mBytesPerFrame
        guard source.count == target.count, let first = source.first,
              first.mDataByteSize % stride == 0 else { return false }
        let frames = first.mDataByteSize / stride
        guard frames > 0, frames <= input.frameCapacity else { return false }
        input.frameLength = frames
        for index in source.indices {
            guard source[index].mDataByteSize == first.mDataByteSize,
                  let dst = target[index].mData else { return false }
            if let src = source[index].mData {
                memcpy(dst, src, Int(first.mDataByteSize))
            } else {
                memset(dst, 0, Int(first.mDataByteSize))
            }
        }
        return true
    }
}
