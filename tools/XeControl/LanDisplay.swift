#if XE_GUI
import SwiftUI
import Network
import ScreenCaptureKit
import VideoToolbox
import AVFoundation
import CoreAudio
import os

private let lanLogLock = OSAllocatedUnfairLock()

private func lanLog(_ msg: String) {
    lanLogLock.lock()
    defer { lanLogLock.unlock() }
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
    let path = NSHomeDirectory() + "/Library/Logs/XeControl-LAN.log"
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile()
        fh.write(Data(line.utf8))
        fh.closeFile()
    } else {
        FileManager.default.createFile(atPath: path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
    }
}

// Match sparse samples between two local traces without transmitting wall
// clocks, desktop contents or a new wire format. Disabled for normal use.
private enum FrameTrace {
    static let enabled = UserDefaults.standard.bool(forKey: "xe.lan.trace")
    static func tag(_ frame: Data) -> UInt64? {
        guard enabled, frame.count >= 32 else { return nil }
        var tag = UInt64(frame.count)
        for i in 0..<24 {
            tag = (tag ^ UInt64(frame[frame.startIndex + i * (frame.count / 24)])) &* 1099511628211
        }
        return tag % 13 == 0 ? tag : nil
    }
    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1_000_000) }
}

private func videoProperty(_ session: VTSession, _ key: CFString) -> String {
    var value: Unmanaged<CFTypeRef>?
    guard VTSessionCopyProperty(session, key: key, allocator: nil, valueOut: &value) == noErr,
          let value else { return "unknown" }
    return String(describing: value.takeRetainedValue())
}

private enum Packet: UInt8 {
    case hello = 1, ok, rejected, offer, parameters = 16, frame, keyRequest = 19, route, soundReady, soundFailed, ping, pong, pcm, timedFrame
}

@MainActor private final class Wire {
    let connection: NWConnection
    var receive: ((Packet, Data) -> Bool)?
    var closed: (() -> Void)?
    let linkHealth = LanLinkHealth()
    var onReady: (() -> Void)?
    var payloadLimit = 8_388_608
    var timestampVideo = false
    var separateSound = false

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            // Keep transport events ordered with path and viability callbacks.
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.closed?()
                case .waiting: self?.linkHealth.waiting()
                case .ready:
                    self?.linkHealth.ready()
                    let ready = self?.onReady
                    self?.onReady = nil
                    ready?()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        read()
    }

    func send(_ type: Packet, _ payload: Data = Data(), completion: @escaping @Sendable () -> Void = {}) {
        var bytes = Data([type.rawValue])
        bytes.append(contentsOf: withUnsafeBytes(of: UInt32(payload.count).bigEndian, Array.init))
        bytes.append(payload)
        connection.send(content: bytes, completion: .contentProcessed { error in
            completion()
            if error != nil { self.connection.cancel() }
        })
    }

    // Receive a batch at a time. Scheduling two separate main-actor
    // callbacks per 10 ms audio packet caused a backlog during UI updates.
    private var pending = Data()
    private func read() {
        connection.receive(minimumIncompleteLength:1,maximumLength:262_144) { [weak self] data, _, done, error in
            // NWConnection is started on .main. Re-arm immediately instead
            // of waiting an extra UI turn per chunk during full-screen entry.
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.linkHealth.receivedBytes()
                    self.pending.append(data)
                }
                while self.pending.count >= 5 {
                    let bytes = self.pending
                    let size = bytes.dropFirst().prefix(4).reduce(0) { $0 * 256 + Int($1) }
                    guard let kind = Packet(rawValue:bytes.first!), size <= self.payloadLimit,
                          kind != .pcm || size <= 19_208 else { return self.connection.cancel() }
                    guard bytes.count >= size + 5 else { break }
                    self.pending = bytes.dropFirst(size + 5)
                    guard self.receive?(kind, Data(bytes.dropFirst(5).prefix(size))) == true
                    else { return self.connection.cancel() }
                }
                if done || error != nil || data == nil { self.connection.cancel() }
                else { self.read() }
            }
        }
    }
}

private func parameterSets(_ format: CMFormatDescription) -> Data? {
    var result = Data()
    for index in 0..<2 {
        var bytes: UnsafePointer<UInt8>?
        var size = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
            parameterSetPointerOut: &bytes, parameterSetSizeOut: &size,
            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == 0,
            let bytes, size <= 65535 else { return nil }
        result.append(contentsOf: [UInt8(size >> 8), UInt8(truncatingIfNeeded: size)])
        result.append(bytes, count: size)
    }
    return result
}

private func videoFormat(_ data: Data) -> CMFormatDescription? {
    let bytes = Array(data)
    guard bytes.count >= 6 else { return nil }
    let first = Int(bytes[0]) * 256 + Int(bytes[1])
    guard first > 0, first + 4 < bytes.count else { return nil }
    let second = Int(bytes[first+2]) * 256 + Int(bytes[first+3])
    guard second + first + 4 == bytes.count else { return nil }
    var format: CMFormatDescription?
    bytes.withUnsafeBufferPointer { buffer in
        let base = buffer.baseAddress!
        let pointers = [base + 2, base + first + 4]
        _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
            parameterSetPointers: pointers, parameterSetSizes: [first, second],
            nalUnitHeaderLength: 4, formatDescriptionOut: &format)
    }
    return format
}

// Some Intel GVA sessions report the requested bitrate while repeatedly
// generating very large frames. Require real backpressure in consecutive
// windows, not just a large IDR or a slow capture source.
struct LanEncoderLoad {
    private var overloaded = false
    mutating func needsSoftware(bytes: Int, frames: Int, skipped: Int, bitrate: Int) -> Bool {
        let excess = frames >= 4 && skipped >= 6 && bytes / frames > (bitrate / 8 / 60) * 4
        defer { overloaded = excess }
        return overloaded && excess
    }
}

private final class Encoder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "xecontrol.capture", qos: .userInteractive)
    private var session: VTCompressionSession?
    private static let capacity = 4
    private let slots = DispatchSemaphore(value: Encoder.capacity)
    @MainActor private var stopped = false
    private var busyDrops = 0
    private var pacing = LanVideoPacing()
    private var latest: CMSampleBuffer?
    private var retry: DispatchWorkItem?
    private var pacedDrops = 0
    private var lastStats = ProcessInfo.processInfo.systemUptime
    private let totals = OSAllocatedUnfairLock(initialState: (failed: 0, submitted: 0, inFlight: 0))
    private let wire: Wire
    private var forceKey = true
    private var inCount = 0
    @MainActor private(set) var encodedCount = 0
    private let mode: String
    private var idle: DispatchWorkItem?
    private let pending = DispatchGroup()
    private let produced = OSAllocatedUnfairLock(initialState: (bytes: 0, frames: 0))
    private var windowStart = ProcessInfo.processInfo.systemUptime
    private var load = LanEncoderLoad()
    private var skipped = 0
    private var hardware = false
    private var monitorRate = false
    private var width = 0, height = 0
    private var bitrate: Int { width <= 1920 ? 8_000_000 : (width <= 2560 ? 13_000_000 : 16_000_000) }
    private let keyRequest = OSAllocatedUnfairLock(initialState: false)

    func requestKey() { keyRequest.withLock { $0 = true } }

    init(_ wire: Wire, mode: String) {
        self.wire = wire
        self.mode = mode
    }

    func configure(_ stream: SCStream, width: Int, height: Int) throws {
        self.width = width
        self.height = height
        guard let session = makeSession(hardware: true) ?? makeSession(hardware: false) else {
            throw CocoaError(.featureUnsupported)
        }
        self.session = session
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            VTCompressionSessionInvalidate(session)
            self.session = nil
            throw error
        }
    }

    private func makeSession(hardware: Bool) -> VTCompressionSession? {
        var session: VTCompressionSession?
        var spec = hardware
            ? [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
            : [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false]
        #if arch(arm64)
        if hardware { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        #endif
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
            refcon: nil, compressionSessionOut: &session)
        guard st == 0, let session else {
            lanLog("encoder create failed hw=\(hardware) st=\(st)")
            return nil
        }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 180,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ProfileLevel: hardware ? kVTProfileLevel_H264_Main_AutoLevel : kVTProfileLevel_H264_Baseline_AutoLevel
        ]
        for (k, v) in settings {
            _ = VTSessionSetProperty(session, key: k, value: v as CFTypeRef)
        }
        // Keep a burst of H.264 from starving the following sound packets.
        let rateLimit = VTSessionSetProperty(session,key:kVTCompressionPropertyKey_DataRateLimits,
                                             value:[bitrate / 8 * 3 / 2,1] as CFArray)
        // Leave room for a new capture before the four transport slots fill.
        // Some encoders ignore this optional property, so retain the idle drain.
        let delay = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount,
                                         value: 1 as CFNumber)
        let prep = VTCompressionSessionPrepareToEncodeFrames(session)
        guard prep == noErr else {
            lanLog("encoder prepare failed hw=\(hardware) prep=\(prep)")
            VTCompressionSessionInvalidate(session)
            return nil
        }
        self.hardware = hardware
        let actual = hardware ? videoProperty(session, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder) : "0"
        let gpu = videoProperty(session, kVTCompressionPropertyKey_UsingGPURegistryID)
        let codec = videoProperty(session, kVTCompressionPropertyKey_EncoderID)
        monitorRate = hardware && codec.hasSuffix(".gva")
        lanLog("encoder ready hw=\(actual) id=\(codec) gpu=\(gpu) \(width)x\(height) delayStatus=\(delay) rateLimit=\(rateLimit)")
        return session
    }

    private func sampleLoad() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - windowStart >= 1 else { return }
        windowStart = now
        let result = produced.withLock { sample in
            defer { sample = (0, 0) }
            return sample
        }
        defer { skipped = 0 }
        guard load.needsSoftware(bytes: result.bytes, frames: result.frames, skipped: skipped, bitrate: bitrate),
              let previous = session else { return }
        monitorRate = false
        guard let next = makeSession(hardware: false) else { return }
        idle?.cancel()
        VTCompressionSessionCompleteFrames(previous, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(previous)
        session = next
        forceKey = true
        lanLog("encoder rate fallback bytes=\(result.bytes) frames=\(result.frames) skipped=\(skipped)")
    }

    private func reportTx(final: Bool = false) {
        let snapshot = totals.withLock { $0 }
        let pending = inCount - snapshot.failed - snapshot.submitted
        lanLog("tx totals mode=\(mode) input=\(inCount + busyDrops + pacedDrops) busy=\(busyDrops) failed=\(snapshot.failed) submitted=\(snapshot.submitted) pending=\(final ? 0 : pending) retired=\(final ? pending : 0) inFlight=\(snapshot.inFlight) paced=\(pacedDrops) limitFPS=\(pacing.fps)")
    }

    @MainActor func stop() {
        stopped = true
        queue.async {
            self.idle?.cancel()
            self.retry?.cancel()
            self.retry = nil
            self.latest = nil
            if let session = self.session { VTCompressionSessionInvalidate(session) }
            self.session = nil
            self.reportTx(final: true)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        if monitorRate { sampleLoad() }
        guard session != nil else { return }
        guard sample.imageBuffer != nil else {
            if inCount == 0 { lanLog("stream sample without imageBuffer (idle/blank)") }
            return
        }
        // Keep at most one unencoded picture. Replacing it must not postpone
        // the scheduled send, even when the desktop becomes static.
        if latest != nil {
            if pacing.fps < 60 { pacedDrops += 1 }
            else {
                busyDrops += 1
                if monitorRate { skipped += 1 }
            }
        }
        latest = sample
        if retry == nil { drainLatest() }
    }

    private func retryLatest(after delay: Double) {
        let work = DispatchWorkItem { [weak self] in
            self?.retry = nil
            self?.drainLatest()
        }
        retry = work
        queue.asyncAfter(deadline: .now() + max(0.001, delay), execute: work)
    }

    private func drainLatest() {
        guard let session, let sample = latest, let image = sample.imageBuffer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastStats >= 10 { lastStats = now; reportTx() }
        let delay = pacing.delay(now: now, inFlight: totals.withLock { $0.inFlight })
        if delay > 0 { return retryLatest(after: delay) }
        guard slots.wait(timeout: .now()) == .success else {
            pacing.busy(now: now)
            return retryLatest(after: 0.008)
        }
        pacing.admitted(now: now)
        latest = nil
        inCount += 1
        if inCount == 1 {
            lanLog("stream first frame \(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) fmt=\(CVPixelBufferGetPixelFormatType(image))")
        }
        let pts = sample.presentationTimeStamp
        // SCStream PTS can predict the next refresh. Prefer actual
        // WindowServer display time for the audio/video timeline.
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]]
        let display = (attachments?.first?[.displayTime] as? NSNumber)?.uint64Value
        let presented = display.map { CMClockMakeHostTimeFromSystemUnits($0) } ?? pts
        let age = CMClockGetTime(CMClockGetHostTimeClock()).seconds - presented.seconds
        let hostUS = age.isFinite && abs(age) < 5 ? UInt64(max(0, presented.convertScale(1_000_000, method: .default).value)) : LanMediaClock.now
        let captureUS = FrameTrace.enabled && age.isFinite && abs(age) < 5
            ? FrameTrace.now - Int64(age * 1_000_000) : 0
        let inputUS = FrameTrace.enabled ? FrameTrace.now : 0
        let requested = keyRequest.withLock { value in
            defer { value = false }
            return value
        }
        let needKey = forceKey || requested
        forceKey = false
        let options = needKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let measuring = monitorRate
        pending.enter()
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
            presentationTimeStamp: sample.presentationTimeStamp, duration: .invalid,
            frameProperties: options, infoFlagsOut: nil) { [self] status, _, encoded in
            defer { pending.leave() }
            guard status == 0, let encoded, let block = encoded.dataBuffer, block.dataLength > 0 else {
                totals.withLock { $0.failed += 1 }
                requestKey()
                slots.signal()
                return
            }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(encoded, createIfNecessary: false) as? [[CFString: Any]]
            let key = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            let sets = key ? encoded.formatDescription.flatMap(parameterSets) : nil
            var data = Data(count: block.dataLength)
            let copied = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            guard copied == 0, !key || sets != nil else {
                totals.withLock { $0.failed += 1 }
                requestKey()
                slots.signal()
                return
            }
            let frame = data
            if measuring { produced.withLock { $0.bytes += frame.count; $0.frames += 1 } }
            let encodedUS = FrameTrace.enabled ? FrameTrace.now : 0
            // VT emits H.264 in decode order. Preserve that FIFO across the
            // main-queue hop, including the parameter sets of a new encoder.
            DispatchQueue.main.async { [self] in
                guard !stopped else { slots.signal(); return }
                encodedCount += 1
                if encodedCount == 1 || encodedCount == 30 || encodedCount == 120 {
                    lanLog("tx mode=\(mode) encoded=\(encodedCount) transport=tcp key=\(key) bytes=\(frame.count)")
                }
                if let sets { wire.send(.parameters, sets) }
                totals.withLock { $0.submitted += 1; $0.inFlight += 1 }
                let sentUS = FrameTrace.enabled ? FrameTrace.now : 0
                let timed = wire.timestampVideo
                wire.send(timed ? .timedFrame : .frame, timed ? LanMediaClock.bytes(hostUS) + frame : frame) {
                    self.totals.withLock { $0.inFlight -= 1 }
                    self.slots.signal()
                }
                if captureUS > 0, let id = FrameTrace.tag(frame) {
                    lanLog("sample tx id=\(id) capture=\(captureUS) sent=\(sentUS) input=\(inputUS) encoded=\(encodedUS) count=\(encodedCount) bytes=\(frame.count) key=\(key ? 1 : 0)")
                }
            }
        }
        if status != 0 {
            totals.withLock { $0.failed += 1 }
            pending.leave()
            if inCount <= 3 { lanLog("encode submit failed status=\(status)") }
            slots.signal()
            forceKey = true
        } else if !hardware {
            // Software H.264 otherwise buffers more pictures than the live queue
            // can hold. Drain each picture to bound latency at the source.
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: sample.presentationTimeStamp)
        } else {
            idle?.cancel()
            let flush = DispatchWorkItem { [weak self] in
                // An empty GVA flush forces the next picture to be an IDR.
                if let self, let session = self.session, self.pending.wait(timeout: .now()) == .timedOut {
                    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
                }
            }
            idle = flush
            queue.asyncAfter(deadline: .now() + .milliseconds(40), execute: flush)
        }
    }
}

// Always use a native full-screen Space, including on displays with a
// camera cutout. Scaling is independent of window and Space management.
@MainActor private final class DisplayLayerView: NSView {
    var modes: LanViewerModes?
    var chinese = false
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer {
        let l = AVSampleBufferDisplayLayer()
        // Map all four edges into the receiving display, even for unlike
        // aspect ratios. Cropping a desktop can hide the menu bar or Dock.
        l.videoGravity = .resize
        l.backgroundColor = NSColor.black.cgColor
        return l
    }
    var displayLayer: AVSampleBufferDisplayLayer? { layer as? AVSampleBufferDisplayLayer }

    override func mouseDown(with event:NSEvent) {
        if event.clickCount == 2 { modes?.toggleFullScreen() }
        else if modes?.isPictureInPicture == true { window?.performDrag(with:event) }
        else { super.mouseDown(with:event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let titles = chinese ? ["铺满屏幕（不裁切）","保持原比例"] : ["Fill screen without cropping","Keep aspect ratio"]
        for (index,title) in titles.enumerated() {
            let item = menu.addItem(withTitle:title,action:#selector(scale(_:)),keyEquivalent:"")
            item.target = self
            item.tag = index
            item.state = displayLayer?.videoGravity == (index == 0 ? .resize : .resizeAspect) ? .on : .off
        }
        menu.addItem(.separator())
        modes?.append(to:menu,chinese:chinese)
        menu.addItem(withTitle:chinese ? "结束接收" : "Stop Viewing",action:#selector(stopViewing),keyEquivalent:"").target = self
        return menu
    }
    @objc private func stopViewing() { window?.close() }

    @objc private func scale(_ item: NSMenuItem) {
        displayLayer?.videoGravity = item.tag == 0 ? .resize : .resizeAspect
        reportViewport()
    }

    func reportViewport() {
        guard let window, let screen = window.screen, let layer = displayLayer else { return }
        let rect = window.convertToScreen(convert(bounds,to:nil))
        let coversScreen = rect.contains(screen.frame) && layer.bounds.size == bounds.size
        lanLog("viewport fill=\(layer.videoGravity == .resize) covers=\(coversScreen) view=\(Int(bounds.width))x\(Int(bounds.height)) screen=\(Int(screen.frame.width))x\(Int(screen.frame.height))")
    }
}

// Only decoded pictures are replaceable. Keep every compressed reference
// frame. Hold a short burst only when there is still time to display it.
private struct LatestPicture<Value: Sendable>: Sendable {
    private var newest = 0
    private var generation = 0
    private var pending = [Value]()
    private(set) var late = 0
    private(set) var replaced = 0
    private(set) var dropped = 0

    mutating func reset(to generation: Int) {
        self.generation = generation
        pending.removeAll()
        newest = 0
    }

    mutating func offer(_ value: Value?, sequence: Int, generation: Int, capacity: Int = 1) -> Bool {
        guard generation == self.generation else { return false }
        guard let value else { dropped += 1; return false }
        guard sequence > newest else { late += 1; return false }
        newest = sequence
        let schedule = pending.isEmpty
        while !pending.isEmpty && pending.count >= capacity {
            pending.removeFirst()
            replaced += 1
        }
        pending.append(value)
        return schedule
    }

    mutating func take() -> Value? {
        pending.isEmpty ? nil : pending.removeFirst()
    }

    mutating func drain() -> [Value] {
        defer { pending.removeAll(keepingCapacity:true) }
        return pending
    }
}

@MainActor private final class Viewer {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    let view: DisplayLayerView
    // Decode explicitly so hardware use is observable on both architectures.
    // The system display layer remains the fallback for unsupported decoders.
    private struct Picture: @unchecked Sendable {
        let image: CVPixelBuffer
        let pts: CMTime
        let tag: UInt64?
        let received: Int64
    }
    private let pictures = OSAllocatedUnfairLock(initialState: LatestPicture<Picture>())
    private var incoming = 0
    private var retired = 0
    private var failures = 0
    private var rxStats: String {
        let (late, replaced, dropped) = pictures.withLock { ($0.late, $0.replaced, $0.dropped) }
        let pending = incoming - enqueued - late - replaced - dropped - retired - failures
        return "input=\(incoming) late=\(late) replaced=\(replaced) vtDrop=\(dropped) failed=\(failures) retired=\(retired) pending=\(pending)"
    }
    private var decoder: VTDecompressionSession?
    private var generation = 0
    private var reportedDecoder = false
    private var direct = false
    var requestKey: (() -> Void)?
    var format: CMFormatDescription? {
        didSet {
            if let oldValue, let format, CMFormatDescriptionEqual(oldValue, otherFormatDescription: format) { return }
            stopDecoder()
            direct = false
            reportedDecoder = false
        }
    }
    func stopDecoder() {
        generation += 1
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        let current = generation
        let drops = pictures.withLock {
            $0.reset(to: current)
            return $0.late + $0.replaced + $0.dropped
        }
        retired = incoming - enqueued - drops - failures
        if incoming > 0 { lanLog("rx totals mode=\(mode) frames=\(enqueued) \(rxStats)") }
        decoder = nil
    }
    private func startDecoder(_ description: CMFormatDescription) {
        let attrs = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                     kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
            decoderSpecification: spec, imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &decoder)
        guard status == noErr, let decoder else {
            direct = true
            lanLog("decoder fallback create=\(status)")
            return
        }
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    }
    private func fallback(_ status: OSStatus) {
        guard !direct else { return }
        failures += 1
        stopDecoder()
        direct = true
        view.displayLayer?.sampleBufferRenderer.flush()
        lanLog("decoder fallback decode=\(status)")
        requestKey?()
    }
    var receivedFrames = 0
    private(set) var enqueued = 0
    private let mode: String
    private var fpsTimer: Task<Void, Never>?

    deinit { fpsTimer?.cancel() }

    init(mode: String) {
        self.mode = mode
        view = DisplayLayerView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
        view.autoresizingMask = [.width, .height]
        window.isReleasedWhenClosed = false
        window.title = "XeControl · LAN Display"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = view
        window.center()
        view.modes = LanViewerModes(window:window,mode:mode)
        view.modes?.present()
        fpsTimer = Task { [weak self] in
            var start = ProcessInfo.processInfo.systemUptime
            var lastReport = start
            var lastCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let fps = Int((Double(self.receivedFrames) / (now - start)).rounded())
                self.window.title = "XeControl · LAN Display · \(fps) fps"
                if now - lastReport >= 9.8 {
                    let rate = Double(self.enqueued - lastCount) / (now - lastReport)
                    let full = self.window.styleMask.contains(.fullScreen)
                    let ready: Bool
                    if #available(macOS 14.4, *) { ready = self.view.displayLayer?.isReadyForDisplay == true }
                    else { ready = self.view.displayLayer?.sampleBufferRenderer.status == .rendering }
                    var counts = ""
                    if #available(macOS 14.4, *), let renderer = self.view.displayLayer?.sampleBufferRenderer,
                       let m = await renderer.videoPerformanceMetrics {
                        let shown = max(1,m.totalNumberOfFrames - m.numberOfDroppedFrames)
                        let delay = Int(m.totalAccumulatedFrameDelay * 1_000_000 / Double(shown))
                        counts = " dropped=\(m.numberOfDroppedFrames) corrupt=\(m.numberOfCorruptedFrames) renderMeanUS=\(delay)"
                    }
                    lanLog("play mode=\(self.mode) at=\(FrameTrace.now) frames=\(self.enqueued) fps=\(String(format: "%.2f", rate)) full=\(full) ready=\(ready)\(counts) \(self.rxStats)")
                    lastReport = now
                    lastCount = self.enqueued
                }
                self.receivedFrames = 0
                start = now
            }
        }
    }

    func display(_ data: Data, at target: UInt64? = nil) -> Bool {
        guard !data.isEmpty, let format, let layer = view.displayLayer else { return false }
        let received = FrameTrace.enabled ? FrameTrace.now : 0
        let tag = FrameTrace.tag(data)
        if layer.sampleBufferRenderer.status == .failed {
            layer.sampleBufferRenderer.flush()
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: data.count,
            flags: 0, blockBufferOut: &block) == 0, let block else { return false }
        let status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        var sample: CMSampleBuffer?
        var size = data.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: target.map { CMTime(value:Int64($0),timescale:1_000_000) } ?? CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard status == 0, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == 0,
            let sample else { return false }
        incoming += 1
        if decoder == nil && !direct { startDecoder(format) }
        guard let decoder else {
            let accepted = enqueue(sample, tag: tag, received: received)
            if !accepted { failures += 1 }
            return accepted
        }
        let sequence = incoming
        let pictures = self.pictures
        let current = generation
        let result = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, flags, image, pts, _ in
            if status == noErr, flags.contains(.frameDropped) {
                _ = pictures.withLock { $0.offer(nil, sequence: sequence, generation: current) }
                return
            }
            guard status == noErr, let image else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == current else { return }
                    self.fallback(status)
                }
                return
            }
            let picture = Picture(image: image, pts: pts, tag: tag, received: received)
            let ahead = pts > CMClockGetTime(CMClockGetHostTimeClock())
            guard pictures.withLock({ $0.offer(picture,sequence:sequence,generation:current,capacity:ahead ? 5 : 1) }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                for next in pictures.withLock({ $0.drain() }) {
                    guard self.generation == current else { break }
                    self.show(next.image, pts: next.pts, tag: next.tag, received: next.received)
                }
            }
        }
        if result != noErr { fallback(result) }
        return true
    }

    private func show(_ image: CVPixelBuffer, pts: CMTime, tag: UInt64?, received: Int64) {
        if !reportedDecoder, let decoder {
            reportedDecoder = true
            let hw = videoProperty(decoder, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder)
            let gpu = videoProperty(decoder, kVTDecompressionPropertyKey_UsingGPURegistryID)
            lanLog("decoder ready hw=\(hw) gpu=\(gpu)")
        }
        var description: CMVideoFormatDescription?
        var output: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == noErr,
              let description, CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
              formatDescription: description, sampleTiming: &timing, sampleBufferOut: &output) == noErr,
              let output, enqueue(output, tag: tag, received: received) else { fallback(-1); return }
    }

    private func enqueue(_ sample: CMSampleBuffer, tag: UInt64?, received: Int64) -> Bool {
        guard let format, let layer = view.displayLayer,
              let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return false }
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
        // The layer uses the host clock. Only bypass its scheduler for
        // late pictures and local-only (untimed) streams.
        if sample.presentationTimeStamp <= CMClockGetTime(CMClockGetHostTimeClock()) {
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        layer.sampleBufferRenderer.enqueue(sample)
        if let tag { lanLog("sample rx id=\(tag) received=\(received) queued=\(FrameTrace.now)") }
        receivedFrames += 1
        enqueued += 1
        if enqueued == 1 || enqueued == 30 || enqueued == 120 {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            lanLog("rx mode=\(mode) enqueued=\(enqueued) \(size.width)x\(size.height)")
            if #available(macOS 14.4, *) {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let layer = view.displayLayer else { return }
                    let renderer = layer.sampleBufferRenderer
                    let metrics = await renderer.videoPerformanceMetrics
                    let counts = metrics.map {
                        "total=\($0.totalNumberOfFrames) dropped=\($0.numberOfDroppedFrames) corrupted=\($0.numberOfCorruptedFrames)"
                    } ?? "metrics=unavailable"
                    lanLog("renderer mode=\(mode) enqueued=\(enqueued) ready=\(layer.isReadyForDisplay) status=\(renderer.status.rawValue) \(counts)")
                }
            }
        }
        return true
    }
}

enum LanPresence {
    @MainActor static func start() {
        InvitationNotifications.shared.start()
        LAN.shared.browse()
    }
    @MainActor static var pending:Bool { LAN.shared.invitation != nil || LAN.shared.mirrorRequest != nil }
}

// One delegate per stream. A delayed callback belongs to its original
// session even if ScreenCaptureKit has already reused the stream address.
@MainActor private final class LanCaptureDelegate: NSObject, SCStreamDelegate {
    var stopped: ((Error) -> Void)?

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        finish(error)
    }

    nonisolated func finish(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, let callback = self.stopped else { return }
            self.stopped = nil
            callback(error)
        }
    }

    static func denied(_ error: Error, preflight: Bool) -> Bool {
        let failure = error as NSError
        return !preflight || (failure.domain == SCStreamErrorDomain &&
                              failure.code == SCStreamError.Code.userDeclined.rawValue)
    }

    static func authorize(preflight: () -> Bool, request: () -> Bool) -> Bool {
        // A grant can require relaunch before it applies to this process.
        preflight() || (request() && preflight())
    }
}

// Only the broad form factor travels over Bonjour. Names are a fallback
// for older peers, never evidence against a known physical model.
fileprivate enum LanMacKind: String {
    case notebook, desktop

    static func legacy(_ name: String) -> Self? {
        let value = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if ["macbook","laptop","notebook","笔记本","筆記型電腦"].contains(where: value.contains) { return .notebook }
        if ["imac","macmini","macstudio","macpro","desktop"].contains(where: value.contains) { return .desktop }
        return nil
    }

    static func physical(model: String, builtIn: Bool, battery: Bool) -> Self {
        // iMac also has a built-in panel. A closed MacBook may show only
        // external screens and newer Apple silicon model IDs say just "Mac".
        legacy(model) ?? (builtIn || battery ? .notebook : .desktop)
    }
}

fileprivate struct LanPeerInfo: Equatable {
    let instance: String?
    let architecture: String?
    let kind: LanMacKind?
    let audio: Bool
    let separateSound: Bool

    init(_ txt: NWTXTRecord?) {
        audio = txt?["audio"] == "1"
        separateSound = audio && txt?["pcm"] == "2"
        instance = txt?["instance"]
        kind = txt?["kind"].flatMap(LanMacKind.init(rawValue:))
        switch txt?["arch"] {
        case "arm64": architecture = "Apple silicon"
        case "x86_64": architecture = "Intel"
        case "rosetta": architecture = "Apple silicon · Rosetta"
        default: architecture = nil
        }
    }

    // Bonjour may temporarily drop TXT on one of the local interfaces.
    // Do not advertise an unidentifiable copy of this Mac as another peer.
    func isLocalAnnouncement(name: String, localName: String, localID: String) -> Bool {
        if let instance, !instance.isEmpty { return instance == localID }
        return name == localName
    }

    // Repeated announcements of one instance on different interfaces are
    // normal. Never graft a conflicting peer's metadata onto a namesake.
    func conflicts(with other: Self) -> Bool {
        instance != other.instance || architecture != other.architecture || kind != other.kind
    }
}

// A saved false permits browsing while hidden. Missing means no choice yet.
private struct LanDiscoveryChoice {
    static let key = "xe.lan.visible"
    private let saved: Bool?
    init(_ defaults: UserDefaults) {
        saved = defaults.object(forKey: Self.key) as? Bool
    }
    var browsing: Bool { saved != nil }
    var visible: Bool { saved == true }
}

// The existing mirror confirmation is the only entry point. Restricted sources
// never start a global audio tap. Sharing system audio remains an explicit choice.
@MainActor private final class LanShareDialog: NSObject {
    private let alert = NSAlert()
    private let choice = NSPopUpButton(frame:NSRect(x:0,y:0,width:260,height:26))
    private let lang: Lang
    private let audio: Bool
    var scope: Int { alert.accessoryView == nil ? 0 : choice.indexOfSelectedItem }
    var shareAudio: Bool { scope == 0 && alert.suppressionButton?.state == .off }

    init(name:String, lang:Lang, extending:Bool, audio:Bool) {
        self.lang = lang
        self.audio = audio
        super.init()
        let t = lang.t
        alert.messageText = (extending ? t("扩展桌面到 ","Extend desktop to ") : t("镜像到 ","Mirror to ")) + name
        alert.addButton(withTitle:t("确认投放","Start sharing"))
        alert.addButton(withTitle:t("取消","Cancel")).keyEquivalent="\u{1b}"
        if extending {
            alert.informativeText = t("仅共享新桌面，声音默认留在本机。仅在可信局域网内共享。",
                                      "Only the new desktop is shared. Audio stays local by default. Use a trusted network.")
        } else {
            choice.addItems(withTitles:[t("整个主屏幕","Entire main display"),t("单个窗口","One window"),t("主屏区域","Screen region")])
            choice.setAccessibilityLabel(t("共享内容","Share content"))
            choice.target = self
            choice.action = #selector(changed)
            alert.accessoryView = choice
            if audio {
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = t("声音仅在本机播放","Keep sound on this Mac")
            }
            changed()
        }
    }
    @objc private func changed() {
        let t = lang.t
        let detail: String
        switch scope {
        case 1: detail = t("只共享接下来选中的窗口，声音留在本机。","Only the selected window is shared. Audio stays local.")
        case 2: detail = t("框内出现的所有内容都会共享，包括通知。声音留在本机。","Everything inside the region is shared, including alerts. Audio stays local.")
        default: detail = t("对方会看到整个主屏幕，包括通知。","Your entire main display is visible, including alerts.") +
            (audio ? t("默认传输所有应用的声音。"," All apps’ audio is shared by default.") : "")
        }
        alert.informativeText = detail + t("仅在可信局域网内共享。"," Use a trusted network.")
        alert.suppressionButton?.isHidden = scope != 0
        alert.buttons.first?.title = scope == 0 ? t("确认投放","Start sharing") : t("下一步","Continue")
        alert.layout()
    }
    func confirm() -> Bool {
        NSApp.activate(ignoringOtherApps:true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

@MainActor final class LAN: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = LAN()
    var openHub:(@MainActor ()->Void)?
    #if XE_TEST
    @Published private(set) var visibleToPeers = false
    private(set) var browsingEnabled = false
    @Published var stopDirectAfterSharing = false
    #else
    @Published private(set) var visibleToPeers: Bool
    private(set) var browsingEnabled: Bool
    @Published var stopDirectAfterSharing = UserDefaults.standard.bool(forKey:"xe.lan.stopDirectAfterSharing") {
        didSet { UserDefaults.standard.set(stopDirectAfterSharing, forKey:"xe.lan.stopDirectAfterSharing") }
    }
    #endif
    var offerTargets:[String] { standbyPeers.filter(acceptsOffer) }
    private var displayLanguage:Lang {
        Lang(rawValue:UserDefaults.standard.string(forKey:"interfaceLanguage") ?? "") ?? .systemDefault
    }

    // Receiving invitations is independent from browsing and any active stream.
    func setVisible(_ visible:Bool) {
        guard !shuttingDown, visibleToPeers != visible else {return}
        browsingEnabled = true
        visibleToPeers=visible
        #if !XE_TEST
        UserDefaults.standard.set(visible,forKey:LanDiscoveryChoice.key)
        #endif
        if visible {browse();return}
        selectionGeneration += 1
        clearOffer()
        let publisher=presenceListener
        presenceListener=nil
        publisher?.cancel()
        update(.publisher,ready:false,issue:false)
        if listener != nil || restoringShare {
            stopPublication()
            // A legacy viewer owns a wire before hello or local approval.
            // Only an established session survives hiding this Mac.
            if !connected {endSession()}
        }
    }

    private let service = "_xecontrol-display._tcp"
    private let presenceService = "_xecontrol-peer._tcp"
    private let presenceID = UUID().uuidString
    @Published var peers: [NWEndpoint] = []
    @Published fileprivate private(set) var peerInfo: [NWEndpoint: LanPeerInfo] = [:]
    @Published fileprivate private(set) var standbyInfo: [String: LanPeerInfo] = [:]
    fileprivate static let localKind = LanMacKind.physical(model: sys("hw.model"),
        builtIn: MachineInfo.notebook, battery: MachineInfo.battery() != nil)

    private static var architecture: String {
        switch XeHost.current {
        case .apple: return "arm64"
        case .intel: return "x86_64"
        case .translated: return "rosetta"
        }
    }

    @Published var standbyPeers: [String] = []
    @Published private(set) var mirrorRequest:String?
    private struct Source: Equatable {
        let id: CGDirectDisplayID
        let uuid: CFUUID
        init?(_ display: CGDirectDisplayID = CGMainDisplayID()) {
            guard CGDisplayIsActive(display) != 0,
                  let token = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
            id = display
            uuid = token
        }
        static func == (lhs: Source, rhs: Source) -> Bool {
            lhs.id == rhs.id && CFEqual(lhs.uuid, rhs.uuid)
        }
    }
    private var captureSource: Source?
    fileprivate private(set) var selection = LanShareSource.screen
    private let sessionGuard = LanSessionGuard()
    private var desktop: XeLANDesktop?
    var registeringDesktop: Bool { desktop != nil && !connected }
    private var captureMonitor: Task<Void, Never>?
    private var extensionInstance: String?
    private var acceptedHello: Data?
    @Published private(set) var extending = false

    // XE1 echoes the receiver's Bonjour instance and its logical size. Neither
    // the mirror token nor a legacy flag 0 can start an extended display.
    struct ExtensionSize: Equatable {
        let width: UInt32
        let height: UInt32
        init?(width: Int, height: Int) {
            guard width.isMultiple(of:2), height.isMultiple(of:2),
                  (480...2560).contains(width), (480...1600).contains(height), max(width,height) >= 640 else { return nil }
            self.width = UInt32(width)
            self.height = UInt32(height)
        }
        static func fit(_ width:Int, _ height:Int) -> Self? {
            guard width > 0, height > 0 else { return nil }
            let scale = min(1.0, 2560 / Double(width), 1600 / Double(height))
            return Self(width:Int(Double(width)*scale) & ~1, height:Int(Double(height)*scale) & ~1)
        }
        func hello(instance: String) -> Data {
            Data(("XE1" + instance).utf8) + Data([UInt8(width >> 8), UInt8(width & 255),
                                                   UInt8(height >> 8), UInt8(height & 255)])
        }
        init?(hello: Data, instance: String) {
            guard hello.count == 43, instance.utf8.count == 36, hello.starts(with: ("XE1" + instance).utf8) else { return nil }
            let bytes = Array(hello.suffix(4))
            self.init(width: Int(bytes[0])*256 + Int(bytes[1]), height: Int(bytes[2])*256 + Int(bytes[3]))
        }
    }
    private var asleep = false
    private var selectionGeneration = 0
    private var acceptingConnections: Bool { !asleep && !shuttingDown && sessionGuard.active }
    private var displayChanged: String {
        lang.t("共享的显示器已变化，请重新选择。","The shared display changed. Choose it again.")
    }
    @Published private(set) var captureDenied = false
    var directAccess: Bool { listener != nil || restoringShare }

    // A marked Intel host can still discover peers and receive their screens.
    // Never infer a permanent hold from old diagnostic reports.
    private var senderPaused: Bool {
        #if arch(x86_64)
        GPUHistory.hasHold()
        #else
        false
        #endif
    }
    private func pauseReason(_ lang: Lang) -> String {
        lang.t("本机已暂停图形测试，暂时只能接收投屏。", "Graphics testing is paused on this Mac. Receiving is still available.")
    }

    fileprivate func checkSharingPermission(_ lang: Lang) -> Bool {
        guard !senderPaused else {
            captureDenied = false
            status = pauseReason(lang)
            return false
        }
        captureDenied = !LanCaptureDelegate.authorize(preflight: CGPreflightScreenCaptureAccess,
                                                       request: CGRequestScreenCaptureAccess)
        if captureDenied {
            status = lang.t("请允许 XeControl 录制屏幕，按系统提示重新打开应用后再共享。",
                            "Allow screen recording for XeControl. Reopen the app if prompted, then share again.")
        }
        return !captureDenied
    }

    fileprivate func openCaptureSettings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    private enum DiscoveryPart { case displays, devices, publisher }
    @Published private var ready=Set<DiscoveryPart>()
    @Published private var failed=Set<DiscoveryPart>()
    @Published private(set) var refreshing=false
    var discoveryReady:Bool {
        ready.contains(.devices) && ready.contains(.displays) && (!visibleToPeers || ready.contains(.publisher))
    }
    var discoveryIssue:Bool { !failed.isEmpty }
    private var scan:Task<Void,Never>?
    private var recovery:Task<Void,Never>?
    private var retrySeconds=3
    private var shuttingDown=false
    private var staleDevices:Task<Void,Never>?
    private var staleDisplays:Task<Void,Never>?
    fileprivate struct OfferTarget: Equatable {
        let endpoint: NWEndpoint
        let instance: String?
        var boundMirror = false
        var acceptsExtension = false
        var separateSound = false
        var audio = false
    }
    func canExtend(to name: String) -> Bool {
        guard let target = available[name], target.acceptsExtension, let instance = target.instance,
              standbyInfo[name]?.instance == instance, UUID(uuidString: instance) != nil else { return false }
        return XeLANDesktop.available && !DisplayPreview.shared.blocked
    }
    @Published private var available:[String:OfferTarget]=[:]
    @Published private var displayInstances:[NWEndpoint:String]=[:]
    private var liveDisplays=Set<NWEndpoint>()
    func reachable(_ endpoint:NWEndpoint)->Bool { liveDisplays.contains(endpoint) }
    func acceptsOffer(_ name:String)->Bool { available[name] != nil }

    // Invitations use the chosen Mac's presence connection, never the public
    // display listener. The receiver must opt in before any display is created.
    struct Invitation {
        let name: String
        var extending = false
        var audio = false
    }
    @Published private(set) var invitation:Invitation?
    @Published private(set) var outbound:Invitation?
    @Published private(set) var waitingForNetwork = false
    private var pending:Wire?
    private var deadline:Task<Void,Never>?
    // An inbound address is only a short-lived nuisance filter, never an
    // identity or permission to share. Ignore ephemeral source ports and names.
    struct QuietPeer: Identifiable {
        let id: NWEndpoint.Host
        let label: String
        let until: ContinuousClock.Instant
    }
    @Published private(set) var quietPeers = [QuietPeer]()
    private var quietTimer: Task<Void,Never>?
    #if XE_TEST
    var quietPeriod: Duration = .seconds(900)
    #else
    private let quietPeriod: Duration = .seconds(900)
    #endif
    private func remoteHost(_ connection: NWConnection) -> NWEndpoint.Host? {
        guard case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint else { return nil }
        return host
    }
    private func muted(_ connection: NWConnection) -> Bool {
        guard let host = remoteHost(connection) else { return false }
        return quietPeers.contains { $0.id == host && $0.until > .now }
    }
    private func ignore(_ candidate: Wire, label: String) {
        if let host = remoteHost(candidate.connection) {
            quietPeers.removeAll { $0.id == host }
            quietPeers.append(QuietPeer(id:host,label:label,until:.now.advanced(by:quietPeriod)))
            pruneQuietPeers()
        }
    }
    func resumeInvitations(from host: NWEndpoint.Host) {
        quietPeers.removeAll { $0.id == host }
        pruneQuietPeers()
    }
    private func pruneQuietPeers() {
        quietTimer?.cancel()
        quietPeers.removeAll { $0.until <= .now }
        guard let next = quietPeers.first else { quietTimer = nil; return }
        quietTimer = Task { [weak self] in
            do { try await Task.sleep(until:next.until,clock:.continuous) } catch { return }
            self?.pruneQuietPeers()
        }
    }
    private var localName:String { Host.current().localizedName ?? "Mac" }
    private func expire(_ candidate:Wire,seconds:Int) {
        deadline?.cancel()
        deadline=Task { [weak self,weak candidate] in
            try? await Task.sleep(for:.seconds(seconds))
            guard !Task.isCancelled,let self,let candidate else {return}
            if pending === candidate { clearOffer() }
            else if wire === candidate && !connected { endSession(lang.t("对方未响应","No response")) }
        }
    }
    private func clearOffer() {
        if invitation != nil { InvitationNotifications.shared.clear() }
        let old=pending
        invitation=nil
        pending=nil
        old?.connection.cancel()
    }
    private func receiveOffer(_ connection:NWConnection) {
        if connected, !hosting, soundTicket != nil, let wire, wire.separateSound,
           let peer = remoteHost(wire.connection), case let .hostPort(host, _) = connection.endpoint,
           host == peer, soundWire == nil {
            acceptSoundWire(connection, main:wire)
            return
        }
        guard acceptingConnections,visibleToPeers,!presenting,!busy,pending == nil,!muted(connection) else {return connection.cancel()}
        let candidate=Wire(connection)
        pending=candidate
        candidate.payloadLimit=192
        candidate.closed={ [weak self,weak candidate] in
            if let self, let candidate, self.pending === candidate { self.clearOffer() }
        }
        candidate.receive={ [weak self,weak candidate] type,data in
            guard let self,let candidate,self.pending === candidate,!self.busy,self.invitation==nil,
                  type == .offer,let flag=data.first else {return false}
            let mode = flag & 0x3f
            candidate.separateSound = flag & 0xc0 == 0xc0
            guard mode == 1 || ((mode == 2 || mode == 3) && data.dropFirst().starts(with:self.presenceID.utf8)),
                  !self.muted(candidate.connection) else {
                candidate.receive = nil
                candidate.send(.rejected) { candidate.connection.cancel() }
                return true
            }
            guard let name = String(data:data.dropFirst(mode == 1 ? 1 : 37),encoding:.utf8),
                  !name.isEmpty, name.count <= 63, name.rangeOfCharacter(from:.controlCharacters) == nil else { return false }
            self.invitation=Invitation(name:name,extending:mode == 2,audio:flag & 0x80 != 0)
            InvitationNotifications.shared.present(name:name,lang:self.displayLanguage,extending:mode == 2,
                expiresIn: TimeInterval(InvitationNotifications.responseSeconds),
                open:{ [weak self,weak candidate] in
                    guard let self,let candidate,pending === candidate else {return}
                    openHub?()
                },accept:{ [weak self,weak candidate] in
                    guard let self,let candidate,pending === candidate else {return}
                    answerOffer(true,lang:displayLanguage)
                },decline:{ [weak self,weak candidate] in
                    guard let self,let candidate,pending === candidate else {return}
                    answerOffer(false,lang:displayLanguage)
                },ignore:{ [weak self,weak candidate] in
                    guard let self,let candidate,pending === candidate else {return}
                    ignore(candidate,label:name)
                    answerOffer(false,lang:displayLanguage)
                })
            self.expire(candidate,seconds:InvitationNotifications.responseSeconds)
            return true
        }
        expire(candidate,seconds:5)
        candidate.start()
    }
    func answerOffer(_ accept:Bool,lang:Lang) {
        guard !accept || (acceptingConnections && !presenting && !DisplayPreview.shared.sceneActive) else { return }
        guard let offer = invitation,let candidate=pending,!busy else {return}
        deadline?.cancel()
        InvitationNotifications.shared.clear()
        pending=nil
        invitation=nil
        guard accept else {
            candidate.send(.rejected) { candidate.connection.cancel() }
            return
        }
        self.lang=lang
        extending = offer.extending
        sessionPeer = offer.name
        soundSupported = offer.audio
        busy=true
        candidate.payloadLimit=8_388_608
        attach(candidate)
        expire(candidate,seconds:45)
        requestDisplay()
    }
    private var presenting=false
    fileprivate func offerTarget(_ name:String, direct:NWEndpoint? = nil) -> OfferTarget? {
        guard let target = available[name] else { return nil }
        if let direct {
            guard liveDisplays.contains(direct), let instance = target.instance, displayInstances[direct] == instance else { return nil }
        }
        return target
    }

    // The menu bar action needs its own explicit approval.
    func confirmSend(to name:String,lang:Lang) {
        guard !busy,!DisplayPreview.shared.sceneActive,!presenting,invitation==nil,let target=available[name] else {return}
        sendApprovedOffer(to:name,target:target,lang:lang)
    }

    fileprivate func sendApprovedOffer(to name:String,target:OfferTarget,lang:Lang,extending:Bool = false) {
        let t=lang.t
        guard !senderPaused else { status = pauseReason(lang); return }
        guard !busy,invitation==nil,available[name]==target, !extending || canExtend(to:name) else {
            status=t("连接条件已变化，请重新选择设备。","Connection changed. Select the device again.")
            openHub?()
            return
        }
        guard acceptingConnections, !presenting, pending == nil else { return }
        presenting = true
        let generation = selectionGeneration
        Task { [weak self] in
            guard let self else { return }
            defer { self.presenting = false }
            await self.chooseSource(to:name,target:target,lang:lang,extending:extending,generation:generation)
        }
    }

    private func chooseSource(to name:String,target:OfferTarget,lang:Lang,extending:Bool,generation:Int) async {
        let t = lang.t
        func current() -> Bool {
            acceptingConnections && generation == selectionGeneration && !busy && pending == nil &&
                !DisplayPreview.shared.sceneActive && available[name] == target
        }
        guard current(), let source = Source() else { return }
        let dialog = LanShareDialog(name:name,lang:lang,extending:extending,audio:target.audio)
        guard dialog.confirm(), current(), source == Source() else { return }
        guard checkSharingPermission(lang) else { openHub?(); return }
        guard current(), source == Source() else { return }
        let choice: LanShareSource?
        do {
            switch dialog.scope {
            case 0: choice = .screen
            case 1: choice = try await LanShareSource.pickWindow(chinese:lang == .zh)
            case 2: choice = try await LanShareSource.pickRegion(chinese:lang == .zh)
            default: return
            }
        } catch {
            guard current(), retainCaptureAccess() else { return }
            status = t("没有可共享的窗口或选区已变化，请重新选择。","No available window or the region changed. Choose again.")
            return
        }
        guard let choice, generation == selectionGeneration else { return }
        guard current(), source == Source(), choice.valid, !extending || canExtend(to:name) else {
            status = t("设备或共享内容已变化，请重新选择。","Device or content changed. Choose again.")
            return
        }
        guard retainCaptureAccess() else { return }
        selection = choice
        soundSupported = target.audio
        startWithSound = !choice.scoped && !extending && target.audio && dialog.shareAudio
        sendOffer(target.endpoint,name:name,lang:lang,source:extending ? nil : source,
                  extensionID:extending ? target.instance : nil)
    }

    private func sendOffer(_ endpoint:NWEndpoint,name:String,lang:Lang,source:Source?,extensionID:String? = nil) {
        guard acceptingConnections, !busy, (source == nil) == (extensionID != nil) else { return }
        extensionInstance = extensionID
        extending = extensionID != nil
        captureSource = source
        clearOffer()
        self.lang=lang
        sessionPeer = name
        outbound=Invitation(name:name,extending:extending,audio:soundSupported)
        busy=true
        hosting=true
        status=""
        let flag: UInt8 = soundSupported ? (available[name]?.separateSound == true ? 0xc0 : 0x80) : 0
        var prefix = Data([flag | 1])
        if let extensionID { prefix = Data([flag | 2]) + Data(extensionID.utf8) }
        else if let target = available[name], target.boundMirror, let instance = target.instance {
            prefix = Data([flag | 3]) + Data(instance.utf8)
        }
        var label = localName.prefix(45)
        while label.utf8.count + prefix.count > 192 { label = label.dropLast() }
        connectOffer(endpoint, name:name, target:available[name], payload:prefix + Data(label.utf8), retry:true)
    }

    // A Bonjour parent can stay in .preparing after its first resolved path
    // fails. Only retry an unsent invitation to the same advertised instance.
    private func connectOffer(_ endpoint:NWEndpoint, name:String, target:OfferTarget?, payload:Data, retry:Bool) {
        let candidate=Wire(NWConnection(to:endpoint,using:tcpOptions))
        candidate.payloadLimit=192
        candidate.separateSound = target?.separateSound == true && soundSupported
        attach(candidate)
        waitingForNetwork=true
        candidate.onReady = { [weak self, weak candidate] in
            guard let self, let candidate, self.wire === candidate else { return }
            guard self.acceptingConnections, self.available[name] == target else {
                return self.endSession(self.lang.t("设备已变化，请重新选择。","Device changed. Select it again."))
            }
            self.expire(candidate,seconds:InvitationNotifications.responseSeconds + 5)
            candidate.send(.offer,payload)
        }
        deadline?.cancel()
        deadline=Task { [weak self, weak candidate] in
            do { try await Task.sleep(for:.seconds(retry ? 3 : 7)) } catch { return }
            guard let self, let candidate, self.wire === candidate, candidate.onReady != nil else { return }
            if retry, let target, target.instance != nil, self.available[name] == target,
               self.acceptingConnections, candidate.connection.currentPath?.unsatisfiedReason != .localNetworkDenied {
                candidate.onReady=nil
                candidate.linkHealth.stop()
                candidate.connection.cancel()
                self.connectOffer(endpoint,name:name,target:target,payload:payload,retry:false)
            } else {
                self.endSession(self.lang.t("未能连接，请检查本地网络权限及对方是否在线。",
                                            "Could not connect. Check Local Network permission and the other Mac."))
            }
        }
        candidate.start()
    }

    // A mirror always requires a local decision on the sender.
    func answerMirror(_ allow:Bool) {
        guard hosting, !extending, !connected, mirrorRequest != nil, let wire else { return }
        InvitationNotifications.shared.clear()
        mirrorRequest=nil
        if allow && senderPaused { return endSession(pauseReason(lang)) }
        guard allow, CGPreflightScreenCaptureAccess() else {
            if allow { captureDenied = true }
            wire.receive = nil
            wire.send(.rejected) { [weak wire] in Task { @MainActor in wire?.connection.cancel() } }
            return
        }
        guard acceptingConnections, let source = captureSource, source == Source() else {
            endSession(displayChanged)
            return
        }
        connected=true
        wire.send(.ok,acceptedHello ?? Data("XM1".utf8))
        Task { await capture(wire) }
    }
    @Published var status = ""
    @Published var hosting = false
    private var streamingActivity: NSObjectProtocol?
    @Published var connected = false {
        didSet {
            guard oldValue != connected else { return }
            if connected {
                // A handshake alone cannot prove a picture arrived. Check only
                // once, since an unchanged desktop may never send another frame.
                deadline?.cancel()
                deadline = Task { [weak self, weak candidate = wire] in
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    guard let self, let candidate, self.wire === candidate, self.connected else { return }
                    let frames = self.hosting ? self.encoder?.encodedCount : self.viewer?.enqueued
                    if (frames ?? 0) == 0 {
                        self.endSession(self.lang.t("未收到首帧，共享已结束。","No first frame arrived. Sharing ended."))
                    }
                }
                streamingActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical], reason: "XeControl live screen sharing")
            } else if let activity = streamingActivity {
                ProcessInfo.processInfo.endActivity(activity)
                streamingActivity = nil
            }
        }
    }
    @Published var busy = false
    private var browser: NWBrowser?
    private var presenceBrowser: NWBrowser?
    private var presenceListener: NWListener?
    private var listener: NWListener?
    private var retrySharing:Task<Void,Never>?
    private var shareDelay=3
    @Published private(set) var restoringShare=false
    private var stream: SCStream?
    private var captureDelegate: LanCaptureDelegate?
    @Published private(set) var sessionPeer: String?
    @Published private(set) var soundSupported = false
    @Published private(set) var soundMode = LanSoundMode.local
    @Published private(set) var soundNotice = ""
    private var startWithSound = false
    private var routeID: UInt8 = 0
    private var audioInput: LanSoundInput?
    private var player: LanSoundPlayer?
    private var clock = LanMediaClock()
    private var soundTask: Task<Void, Never>?
    private var lastPing: UInt64 = 0
    private var routeStarted: UInt64 = 0
    private var acceptedBlocks = 0
    private var failedBlocks = 0
    private var expiredBlocks = 0
    private var pulseTask: Task<Void,Never>?

    // Opt-in timing test with tests/xe_lan_av_pulse.swift. Sample only the
    // black/white marker in the presented buffer, not enqueue times. Never
    // persist pixels or sound. The DAC and panel are outside this measurement.
    private func observePulse(_ output:LanSoundPlayer) {
        guard #available(macOS 14.4, *), FrameTrace.enabled,
              UserDefaults.standard.bool(forKey:"xe.lan.pulse"),
              let renderer = viewer?.view.displayLayer?.sampleBufferRenderer else { return }
        pulseTask = Task { [weak output,weak renderer] in
            var bright = false, audio: Int64 = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(5)) } catch { return }
                guard let output, let renderer else { return }
                let onset = output.pulseUS
                if onset > audio {
                    audio = onset
                    lanLog("pulse audio us=\(onset)")
                }
                guard let image = renderer.displayedPixelBuffer(),
                      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                      CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { continue }
                defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
                guard let plane = CVPixelBufferGetBaseAddressOfPlane(image,0) else { continue }
                let width = CVPixelBufferGetWidthOfPlane(image,0)
                let row = CVPixelBufferGetHeightOfPlane(image,0)/2
                guard width >= 100, row > 0 else { continue }
                let y = plane.advanced(by:row*CVPixelBufferGetBytesPerRowOfPlane(image,0)).assumingMemoryBound(to:UInt8.self)
                let on = y[width/2] > 185 && y[width/2-width/20] < 60 && y[width/2+width/20] < 60
                if on && !bright { lanLog("pulse video us=\(LanMediaClock.now)") }
                bright = on
            }
        }
    }

    // A separate ordered stream keeps a large keyframe or a TCP retransmit
    // on the picture connection from blocking real-time PCM. Reuse the
    // accepted peer and port. No additional listener or standing permission.
    private var soundWire: Wire?
    private var soundTicket: Data?
    private var soundWireReady = false
    private var soundDeadline: Task<Void,Never>?

    private func closeSoundWire() {
        soundDeadline?.cancel()
        soundDeadline = nil
        soundWire?.connection.cancel()
        soundWire = nil
        soundWireReady = false
        soundTicket = nil
    }

    private func bindSoundWire(_ lane:Wire, main:Wire) {
        soundWire = lane
        lane.payloadLimit = 40
        lane.closed = { [weak self,weak lane,weak main] in
            guard let self, let lane, soundWire === lane, let main, wire === main else { return }
            closeSoundWire()
            if hosting { lanLog("audio tx transport=multiplexed") }
            if hosting && audioInput == nil && soundMode != .local { beginInput(main) }
        }
        soundDeadline = Task { [weak lane] in
            do { try await Task.sleep(for:.milliseconds(1100)) } catch { return }
            lane?.closed?()
        }
    }

    private func acceptSoundWire(_ connection:NWConnection, main:Wire) {
        let lane = Wire(connection)
        bindSoundWire(lane,main:main)
        lane.receive = { [weak self,weak lane,weak main] type, data in
            guard let self, let lane, soundWire === lane, let main, wire === main else { return false }
            if soundWireReady {
                return type == .pcm && soundPacket(type,data,main)
            }
            guard let ticket = soundTicket, type == .soundReady, data == ticket.prefix(16) else { return false }
            soundDeadline?.cancel()
            soundTicket = nil
            soundWireReady = true
            lane.payloadLimit = 19_208
            lane.send(.soundReady,Data(ticket.suffix(16)))
            lanLog("audio rx transport=dedicated")
            return true
        }
        lane.start()
    }

    private func connectSoundWire(_ main:Wire, ticket:Data, endpoint:NWEndpoint) {
        let options = tcpOptions
        options.serviceClass = .interactiveVoice
        let lane = Wire(NWConnection(to:endpoint,using:options))
        bindSoundWire(lane,main:main)
        lane.onReady = { [weak lane] in lane?.send(.soundReady,Data(ticket.prefix(16))) }
        lane.receive = { [weak self,weak main,weak lane] type,data in
            guard let self, let main, wire === main, let lane, soundWire === lane,
                  !soundWireReady, type == .soundReady, data == ticket.suffix(16) else { return false }
            soundDeadline?.cancel()
            soundWireReady = true
            lanLog("audio tx transport=dedicated")
            beginInput(main)
            return true
        }
        lane.start()
    }

    private func stopSound() {
        closeSoundWire()
        pulseTask?.cancel()
        pulseTask = nil
        soundTask?.cancel()
        soundTask = nil
        audioInput?.stop()
        audioInput = nil
        wire?.timestampVideo = false
        if let player {
            player.stop()
            lanLog("audio rx end mode=\(soundMode) \(player.report) \(clock.report)")
        }
        if hosting && soundMode != .local { lanLog("audio tx end mode=\(soundMode) blocks=\(acceptedBlocks)") }
        player = nil
        soundMode = .local
        clock = LanMediaClock()
        acceptedBlocks = 0
        failedBlocks = 0
        expiredBlocks = 0
    }

    func selectSound(_ mode: LanSoundMode) {
        guard connected, hosting, soundSupported, let wire else { return }
        startWithSound = false
        soundNotice = ""
        stopSound()
        routeID &+= 1
        soundMode = mode
        wire.send(.route,Data([routeID,mode.rawValue]))
        lanLog("audio tx route=\(mode)")
        guard mode != .local else { return }
        lastPing = LanMediaClock.now
        routeStarted = lastPing
        soundTask = Task { [weak self, weak wire] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
                guard let self, let wire, self.wire === wire else { return }
                let now = LanMediaClock.now
                if now > lastPing + 5_000_000 || (audioInput == nil && now > routeStarted + 8_000_000) {
                    audioFailure("timeout")
                    return
                }
            }
        }
    }

    private func audioFailure(_ reason: String) {
        lanLog("audio failed \(reason)")
        selectSound(.local)
        soundNotice = lang.t("声音已回到本机。请检查系统录音权限、网络和对方的输出设备。","Sound returned to this Mac. Check system audio permission, network and remote output.")
    }

    // The receiver acknowledges a specific route only after opening its
    // output and synchronizing clocks. A delayed reply cannot mute a new session.
    private func beginInput(_ wire: Wire) {
        let input = LanSoundInput()
        audioInput = input
        input.onFailure = { [weak self, weak input, weak wire] in
            guard let self, let input, let wire, self.wire === wire, self.audioInput === input else { return }
            self.audioFailure("input interrupted")
        }
        let slots = DispatchSemaphore(value: 18)
        do {
            try input.start(muteLocal: soundMode == .remote) { [weak self, weak input, weak wire] stamp, bytes in
                guard slots.wait(timeout:.now()) == .success else { return }
                DispatchQueue.main.async { [weak self, weak input, weak wire] in
                    guard let self, let wire, let input, self.wire === wire, self.audioInput === input,
                          bytes.count <= 19_200 else { slots.signal(); return }
                    self.acceptedBlocks += 1
                    let destination = self.soundWireReady ? (self.soundWire ?? wire) : wire
                    destination.send(.pcm,LanMediaClock.bytes(stamp) + bytes) { slots.signal() }
                }
            }
            lastPing = LanMediaClock.now
            wire.timestampVideo = true
            lanLog("audio tap active mode=\(soundMode)")
        } catch { audioFailure("tap \(error)") }
    }

    private func soundPacket(_ type: Packet, _ data: Data, _ wire: Wire) -> Bool {
        let now = LanMediaClock.now
        switch type {
        case .route where !hosting:
            guard data.count == 2, let mode = LanSoundMode(rawValue:data[1]) else { return false }
            stopSound()
            routeID = data[0]
            soundMode = mode
            guard mode != .local else { return true }
            let output = LanSoundPlayer()
            output.onFailure = { [weak self,weak output,weak wire] in
                guard let self, let output, let wire, self.wire === wire, self.player === output else { return }
                wire.send(.soundFailed,Data([self.routeID]))
                self.stopSound()
            }
            do { try output.start() } catch {
                wire.send(.soundFailed,Data([routeID]))
                stopSound()
                return true
            }
            player = output
            observePulse(output)
            lanLog("audio rx route=\(mode)")
            soundTask = Task { [weak wire] in
                var count = 0
                while !Task.isCancelled {
                    guard let wire else { return }
                    wire.send(.ping,LanMediaClock.bytes(LanMediaClock.now))
                    count += 1
                    do { try await Task.sleep(for:.milliseconds(count < 20 ? 24 : 300)) } catch { return }
                }
            }
        case .ping where hosting && data.count == 8:
            lastPing = now
            wire.send(.pong,data + LanMediaClock.bytes(now))
        case .pong where !hosting && data.count == 16:
            guard player != nil, let sent = LanMediaClock.stamp(data),
                  let remote = LanMediaClock.stamp(data.suffix(8)) else { return true }
            let wasReady = clock.ready
            // Measure more than one short radio burst before choosing the
            // initial buffer. Five quick pongs often precede the first stall.
            if clock.sync(sent:sent,remote:remote,now:now,minimumSamples:12), !wasReady, clock.ready {
                clock.preparePlayback()
                lanLog("audio rx primed \(clock.report)")
                var ready = Data([routeID])
                if wire.separateSound, visibleToPeers, presenceListener != nil {
                    let ticket = withUnsafeBytes(of:UUID().uuid) { Data($0) }
                        + withUnsafeBytes(of:UUID().uuid) { Data($0) }
                    soundTicket = ticket
                    ready.append(ticket)
                }
                wire.send(.soundReady,ready)
            }
        case .soundReady where hosting && (data.count == 1 || (wire.separateSound && data.count == 33)):
            guard data.first == routeID, soundMode != .local, audioInput == nil, soundWire == nil else { return true }
            if data.count == 33, case let .hostPort(host,port) = wire.connection.currentPath?.remoteEndpoint {
                connectSoundWire(wire,ticket:Data(data.dropFirst()),endpoint:.hostPort(host:host,port:port))
            } else { beginInput(wire) }
        case .soundFailed where hosting && data.count == 1:
            if data.first == routeID, soundMode != .local { audioFailure("remote output") }
        case .pcm where !hosting:
            guard let player else { return true }
            guard data.count > 8, data.count.isMultiple(of:4), let stamp = LanMediaClock.stamp(data) else {
                wire.send(.soundFailed,Data([routeID]))
                stopSound()
                return true
            }
            let target = clock.target(stamp,audio:true,now:now)
            if let target, player.enqueue(Data(data.dropFirst(8)),at:target) {
                expiredBlocks = 0
                acceptedBlocks += 1
                failedBlocks = 0
                if acceptedBlocks % 500 == 0 { lanLog("audio rx mode=\(soundMode) \(player.report) \(clock.report)") }
            } else {
                failedBlocks += 1
                let duration = UInt64((data.count - 8) / 4) * 1000 / 48
                expiredBlocks = (target.map { $0 + duration <= now } ?? false) ? expiredBlocks + 1 : 0
                clock.missedAudio(count: expiredBlocks)
                if failedBlocks >= 100 {
                    wire.send(.soundFailed,Data([routeID]))
                    stopSound()
                }
            }
        case .timedFrame where !hosting:
            guard data.count > 8, let stamp = LanMediaClock.stamp(data) else { return false }
            let target = clock.target(stamp,audio:false,now:now)
            return viewer?.display(Data(data.dropFirst(8)),at:target) == true
        default: return false
        }
        return true
    }

    private var encoder: Encoder?
    private var wire: Wire?
    private var viewer: Viewer?
    private var lang = Lang.systemDefault

    override init() {
        #if !XE_TEST
        let choice = LanDiscoveryChoice(.standard)
        visibleToPeers = choice.visible
        browsingEnabled = choice.browsing
        #endif
        super.init()
        sessionGuard.observe { [weak self] active in
            guard let self else { return }
            if active { self.rescan(); return }
            self.selectionGeneration += 1
            if self.pending != nil || self.wire != nil {
                self.endSession(self.lang.t("锁屏或切换用户已结束共享，请重新邀请。",
                                           "Sharing ended on lock or user switch. Invite again."))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(terminate),
            name: NSApplication.willTerminateNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(willSleep),
            name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(woke),
            name:NSWorkspace.didWakeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(foreground),
            name:NSApplication.didBecomeActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(checkCaptureSource),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
    }

    #if XE_TEST
    // Rendering a test window also touches LAN.shared. A test process must
    // never advertise a second copy of the user's Mac on the local network.
    let loopbackOnly = true
    private var savedPeers: (names:[String], targets:[String:OfferTarget])?
    func setPreviewPeers(_ names:[String]) {
        precondition(loopbackOnly && peers.isEmpty)
        if names.isEmpty {
            if let savedPeers {
                standbyPeers = savedPeers.names
                available = savedPeers.targets
                self.savedPeers = nil
            }
            return
        }
        if savedPeers == nil { savedPeers = (standbyPeers,available) }
        standbyPeers = names
        available = Dictionary(uniqueKeysWithValues:names.map {
            ($0,OfferTarget(endpoint:.hostPort(host:"127.0.0.1",port:9),instance:nil))
        })
    }
    var sharePort:NWEndpoint.Port? {listener?.port}
    var canAcceptViewer:Bool {(listener?.port?.rawValue ?? 0)>0 && wire==nil}
    func loseAdvertisement() {precondition(loopbackOnly); listener?.cancel()}
    func localOffer(port:NWEndpoint.Port) {
        precondition(loopbackOnly)
        guard let source = Source() else { preconditionFailure("no active main screen") }
        sendOffer(.hostPort(host:"127.0.0.1",port:port),name:"Local",lang:.en,source:source)
    }
    func localExtension(port: NWEndpoint.Port, receiver: LAN) {
        precondition(loopbackOnly && receiver.loopbackOnly)
        sendOffer(.hostPort(host:"127.0.0.1",port:port),name:"Local",lang:.en,source:nil,extensionID:receiver.presenceID)
    }
    var localExtensionAccepted: Bool { extending && hosting && acceptedHello != nil }
    var localHasSource: Bool { captureSource != nil || desktop != nil || stream != nil }
    func localWrongAcknowledgement() {
        precondition(loopbackOnly && localExtensionAccepted)
        wire?.send(.ok,Data("XM1".utf8))
    }
    func localSleep(_ sleeping: Bool) {
        precondition(loopbackOnly)
        if sleeping { willSleep() } else { woke() }
    }
    func localCloseCallback() -> () -> Void {
        precondition(loopbackOnly)
        return wire!.closed!
    }
    func listenForLocalOffers() -> NWEndpoint.Port? {ready.contains(.publisher) ? presenceListener?.port : nil}
    #endif
    private var tcpOptions: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.disableAckStretching = true
        // Static desktops may produce no frames. Probe the TCP peer, not fps.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 20
        let options=NWParameters(tls:nil,tcp:tcp)
        options.serviceClass = .interactiveVideo
        #if XE_TEST
        if loopbackOnly { options.requiredInterfaceType = .loopback }
        #endif
        return options
    }

    @objc private func willSleep() {
        asleep = true
        selectionGeneration += 1
        if pending != nil || wire != nil {
            endSession(lang.t("睡眠已结束共享，请重新邀请。","Sharing ended for sleep. Invite again."))
        }
    }
    @objc private func woke() {
        asleep = false
        rescan()
    }
    @objc private func foreground() {
        checkCaptureSource()
        if discoveryIssue { rescan() }
        if captureDenied && CGPreflightScreenCaptureAccess() {
            captureDenied = false
            if !busy { status = lang.t("已允许录屏，请重新选择共享方式。","Screen recording allowed. Choose how to share again.") }
        }
    }

    private func update(_ part:DiscoveryPart,ready online:Bool,issue:Bool) {
        if online { ready.insert(part) } else { ready.remove(part) }
        if issue { failed.insert(part) } else { failed.remove(part) }
        if discoveryReady {
            retrySeconds=3
            recovery?.cancel()
            recovery=nil
        }
    }

    // NWBrowser recovers from .waiting by itself. Only rebuild terminated
    // watchers, and never repeatedly ask for a denied permission.
    private func recover(_ error:NWError?) {
        if case .dns(let code)?=error,code == -65555 || code == -65570 {return}
        guard !shuttingDown,recovery==nil else {return}
        let delay=retrySeconds
        retrySeconds=min(60,delay*2)
        recovery=Task { [weak self] in
            try? await Task.sleep(for:.seconds(delay))
            guard let self,!Task.isCancelled else {return}
            recovery=nil
            if discoveryIssue {rescan()}
        }
    }

    func rescan() {
        guard browsingEnabled,!refreshing,!shuttingDown else {return}
        refreshing=true
        // Healthy browsers already listen continuously. Read their live sets
        // without withdrawing endpoints or disabling usable device cards.
        if failed.contains(.devices) {
            presenceBrowser?.cancel()
            presenceBrowser=nil
        } else if let presenceBrowser,ready.contains(.devices) {
            acceptResults(presenceBrowser.browseResults,displays:false)
        }
        if failed.contains(.displays) {
            browser?.cancel()
            browser=nil
        } else if let browser,ready.contains(.displays) {
            acceptResults(browser.browseResults,displays:true)
        }
        if failed.contains(.publisher) {
            presenceListener?.cancel()
            presenceListener=nil
        }
        failed.removeAll()
        browse()
        scan?.cancel()
        scan=Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(400))
            guard !Task.isCancelled,let self else {return}
            refreshing=false
        }
    }

    // Bonjour often withdraws one interface just before announcing another.
    // Retain the card briefly, never the right to connect to a lost endpoint.
    private func acceptResults(_ results:Set<NWBrowser.Result>,displays:Bool) {
        var labels=[String:LanPeerInfo](), endpoints=[String:NWEndpoint]()
        var offers=[String:OfferTarget](), instances=[NWEndpoint:String]()
        let index = LanPeerIndex(results, displays:displays, localName:localName, localID:presenceID)
        for row in index.rows where !row.ambiguous {
            let info = LanPeerInfo(row.txt)
            endpoints[row.name] = row.endpoint
            if !row.hideInfo { labels[row.name] = info }
            if displays {
                instances[row.endpoint] = info.instance
            } else if row.canReceive {
                offers[row.name] = OfferTarget(endpoint:row.endpoint,instance:info.instance,
                    boundMirror:row.txt?["mirror"] == "XM2" && info.instance.flatMap(UUID.init(uuidString:)) != nil,
                    acceptsExtension:row.canExtend,separateSound:info.separateSound,audio:info.audio)
            }
        }
        let names=endpoints.keys.sorted{$0.localizedStandardCompare($1) == .orderedAscending}
        if displays {
            lanLog("discovery displays=\(names.count)")
            let current=names.compactMap{endpoints[$0]}
            liveDisplays=Set(current)
            let previous = displayInstances
            if displayInstances != instances { displayInstances = instances }
            let meta=Dictionary(uniqueKeysWithValues:names.compactMap { name -> (NWEndpoint,LanPeerInfo)? in
                guard let endpoint=endpoints[name],let label=labels[name] else {return nil}
                return (endpoint,label)
            })
            let absent=peers.filter{ ep in
                guard case .service(let name,_,_,_)=ep else {return false}
                return endpoints[name] == nil && !(previous[ep].map { instances.values.contains($0) } ?? false)
            }
            let cards = current + absent
            let metadata = peerInfo.filter{absent.contains($0.key)}.merging(meta){_,new in new}
            if peers != cards { peers = cards }
            if peerInfo != metadata { peerInfo = metadata }
            staleDisplays?.cancel()
            if !absent.isEmpty {
                staleDisplays=Task { [weak self] in
                    try? await Task.sleep(for:.seconds(4))
                    guard !Task.isCancelled,let self else {return}
                    peers=current;peerInfo=meta
                }
            }
        } else {
            lanLog("discovery standby=\(names.count) offers=\(offers.count)")
            if available != offers { available = offers }
            let live = Set(index.rows.compactMap { $0.txt?["instance"] })
            let absent = standbyPeers.filter { name in
                endpoints[name] == nil && !(standbyInfo[name]?.instance.map(live.contains) ?? false)
            }
            let cards = Array(Set(names+absent)).sorted{$0.localizedStandardCompare($1) == .orderedAscending}
            let metadata = standbyInfo.filter{absent.contains($0.key)}.merging(labels){_,new in new}
            if standbyPeers != cards { standbyPeers = cards }
            if standbyInfo != metadata { standbyInfo = metadata }
            staleDevices?.cancel()
            if !absent.isEmpty {
                staleDevices=Task { [weak self] in
                    try? await Task.sleep(for:.seconds(4))
                    guard !Task.isCancelled,let self else {return}
                    standbyPeers=names;standbyInfo=labels
                }
            }
        }
    }

    private func startBrowser(displays:Bool) {
        #if XE_TEST
        if loopbackOnly {return}
        #endif
        let part:DiscoveryPart=displays ? .displays : .devices
        let serviceType=displays ? service : presenceService
        let b=NWBrowser(for:.bonjourWithTXTRecord(type:serviceType,domain:nil),using:tcpOptions)
        if displays {browser=b} else {presenceBrowser=b}
        b.stateUpdateHandler={ [weak self,weak b] state in
            Task { @MainActor in
                guard let self,let b,(displays ? self.browser : self.presenceBrowser) === b else {return}
                switch state {
                case .ready:
                    self.update(part,ready:true,issue:false)
                    self.acceptResults(b.browseResults,displays:displays)
                case .waiting,.failed,.cancelled:
                    self.update(part,ready:false,issue:true)
                    self.acceptResults([],displays:displays)
                    if case .failed(let error)=state {self.recover(error)}
                default: break
                }
            }
        }
        b.browseResultsChangedHandler={ [weak self,weak b] _,_ in
            Task { @MainActor in
                guard let self,let b,(displays ? self.browser : self.presenceBrowser) === b else {return}
                if self.ready.contains(part) { self.acceptResults(b.browseResults,displays:displays) }
            }
        }
        b.start(queue:.main)
    }
    func browse() {
        guard browsingEnabled,!shuttingDown else { return }
        if browser==nil {startBrowser(displays:true)}
        if presenceBrowser==nil {startBrowser(displays:false)}
        guard visibleToPeers,presenceListener==nil else {return}
        guard let pl=try? NWListener(using:tcpOptions) else {
            update(.publisher,ready:false,issue:true)
            recover(nil)
            return
        }
        presenceListener=pl
        pl.service = .init(name:localName,type:presenceService,
            txtRecord:NWTXTRecord(["arch":Self.architecture,"instance":presenceID,"receive":"1","kind":Self.localKind.rawValue,"extend":"XE1","mirror":"XM2","audio":"1","pcm":"2"]))
        #if XE_TEST
        if loopbackOnly {pl.service=nil}
        #endif
        pl.newConnectionHandler={ [weak self,weak pl] connection in
            Task { @MainActor in
                guard let self,let pl,self.presenceListener === pl else { return connection.cancel() }
                self.receiveOffer(connection)
            }
        }
        pl.stateUpdateHandler={ [weak self,weak pl] state in
            Task { @MainActor in
                guard let self,let pl,self.presenceListener === pl else {return}
                switch state {
                case .ready: self.update(.publisher,ready:true,issue:false)
                case .waiting,.failed,.cancelled:
                    self.update(.publisher,ready:false,issue:true)
                    if case .failed(let error)=state {self.recover(error)}
                default:break
                }
            }
        }
        pl.start(queue:.main)
    }

    func window(_ window:NSWindow, willUseFullScreenPresentationOptions proposedOptions:NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        guard window === viewer?.window else { return proposedOptions }
        var options = proposedOptions.subtracting([.hideDock,.hideMenuBar])
        options.formUnion([.fullScreen,.autoHideDock,.autoHideMenuBar,.autoHideToolbar])
        return options
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { viewer?.view.modes?.fullScreenFailed(window) }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { viewer?.view.modes?.fullScreenFailed(window) }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === viewer?.window else { return }
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView?.layoutSubtreeIfNeeded()
        lanLog("viewer fullscreen=true")
        viewer?.view.reportViewport()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === viewer?.window else { return }
        window.styleMask.remove(.fullSizeContentView)
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        lanLog("viewer fullscreen=false")
    }

    @objc func terminate() {
        shuttingDown=true
        quietTimer?.cancel()
        quietPeers.removeAll()
        recovery?.cancel()
        browser?.cancel()
        browser=nil
        presenceBrowser?.cancel()
        presenceBrowser=nil
        presenceListener?.cancel()
        presenceListener=nil
        staleDevices?.cancel()
        staleDisplays?.cancel()
        scan?.cancel()
        stop()
    }

    func windowWillClose(_ notification: Notification) {
        guard let viewer, let window = notification.object as? NSWindow, window === viewer.window else { return }
        viewer.stopDecoder()
        self.viewer = nil
        stop()
    }

    // The public display listener is opt-in. A viewer only owns its session.
    private func stopPublication() {
        retrySharing?.cancel()
        retrySharing=nil
        restoringShare=false
        shareDelay=3
        let previous=listener
        listener=nil
        previous?.cancel()
    }

    func stop(_ message: String = "") {
        stopPublication()
        endSession(message)
    }

    func endSession(_ message:String="") {
        selectionGeneration += 1
        if connected && directAccess && stopDirectAfterSharing { stopPublication() }
        deadline?.cancel()
        clearOffer()
        stopSound()
        soundSupported = false
        sessionPeer = nil
        startWithSound = false
        soundNotice = ""
        outbound=nil
        waitingForNetwork=false
        wire?.linkHealth.stop()
        wire?.connection.cancel()
        wire = nil
        selection = .screen
        captureSource = nil
        captureMonitor?.cancel()
        captureMonitor = nil
        acceptedHello = nil
        extensionInstance = nil
        extending = false
        encoder?.stop()
        encoder = nil
        captureDelegate?.stopped = nil
        captureDelegate = nil
        if let stream { stream.stopCapture { _ in } }
        stream = nil
        let released = desktop
        desktop = nil
        released?.invalidate()
        viewer?.stopDecoder()
        viewer?.window.delegate = nil
        viewer?.window.close()
        viewer = nil
        if mirrorRequest != nil {InvitationNotifications.shared.clear()}
        mirrorRequest=nil
        busy = listener != nil || restoringShare
        hosting = listener != nil || restoringShare
        connected = false
        if let port=listener?.port {
            status=[message,"TCP "+String(port.rawValue)].filter{!$0.isEmpty}.joined(separator:" · ")
        } else {status=message}
    }

    func host(lang: Lang) {
        guard acceptingConnections,visibleToPeers,!busy,!DisplayPreview.shared.sceneActive else {return}
        clearOffer()
        self.lang = lang
        busy = true
        hosting = true
        publishSharing()
    }

    private func retryPublication() {
        guard visibleToPeers,!shuttingDown,retrySharing == nil else {return}
        restoringShare=true
        listener?.cancel()
        listener=nil
        let delay=shareDelay
        shareDelay=min(60,2*delay)
        retrySharing=Task { [weak self] in
            try? await Task.sleep(for:.seconds(delay))
            guard !Task.isCancelled,let self,restoringShare else {return}
            retrySharing=nil
            publishSharing()
        }
    }

    private func publishSharing() {
        guard let listener=try? NWListener(using:tcpOptions) else {return retryPublication()}
        self.listener=listener
        let name = Host.current().localizedName ?? "Mac"
        let resolution = lang.t("主屏幕镜像","Main Screen Mirroring")
        let txt = NWTXTRecord(["host": name, "resolution": resolution, "audio":"1", "arch": Self.architecture,"instance":presenceID,"kind":Self.localKind.rawValue])
        listener.service = .init(name: "\(name) · \(resolution)", type: service, txtRecord: txt)
        #if XE_TEST
        if loopbackOnly {listener.service=nil}
        #endif
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.acceptingConnections, self.listener === listener, self.wire == nil else { return connection.cancel() }
                guard !self.muted(connection) else { return connection.cancel() }
                self.open(connection)
            }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self,let listener,self.listener === listener else { return }
                switch state {
                case .ready:
                    self.restoringShare=false
                    self.shareDelay=3
                    self.status="TCP \(listener.port?.rawValue ?? 0)"
                case .waiting: self.restoringShare=true
                case .failed,.cancelled: self.retryPublication()
                default: break
                }
            }
        }
        listener.start(queue: .main)
    }

    func connect(_ endpoint: NWEndpoint, lang: Lang) {
        guard acceptingConnections, !busy, !DisplayPreview.shared.sceneActive else { return }
        clearOffer()
        self.lang = lang
        busy = true
        status = lang.t("连接中","Connecting")
        soundSupported = peerInfo[endpoint]?.audio == true
        open(NWConnection(to: endpoint, using: tcpOptions))
        requestDisplay()
    }
    private func requestDisplay() {
        if extending {
            guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()),
                  let size = ExtensionSize.fit(mode.width,mode.height) else {
                return endSession(lang.t("无法协商扩展屏尺寸。","Cannot negotiate the extended display size."))
            }
            acceptedHello = size.hello(instance:presenceID)
        } else {
            acceptedHello = Data("XM1".utf8)
        }
        if soundSupported { acceptedHello?.append(Data("XA1".utf8)) }
        if let acceptedHello { wire?.send(.hello,acceptedHello) }
    }

    private func open(_ connection: NWConnection) {
        let wire = Wire(connection)
        attach(wire)
        expire(wire,seconds:45)
        wire.start()
    }

    private func attach(_ wire:Wire) {
        let connection=wire.connection
        self.wire = wire
        wire.linkHealth.watch(connection) { [weak self,weak wire] event in
            guard let self, let wire, self.wire === wire else { return }
            switch event {
            case .waiting: self.waitingForNetwork = true
            case .restored:
                if self.connected && self.waitingForNetwork && !self.hosting { wire.send(.keyRequest) }
                self.waitingForNetwork = false
            case .expired:
                self.endSession(self.lang.t("网络连接已中断，请重新邀请。","Network connection lost. Invite again."))
            case .denied:
                self.endSession(self.lang.t("本地网络访问受限。请检查系统权限，再重新邀请。",
                                            "Local network access is blocked. Check permission and invite again."))
            }
        }
        wire.closed = { [weak self, weak wire] in
            guard let self, let wire, self.wire === wire else { return }
            lanLog("wire closed hosting=\(self.hosting) connected=\(self.connected)")
            self.endSession(self.lang.t("连接已断开","Disconnected"))
        }
        wire.receive = { [weak self, weak wire, weak connection] type, data in
            guard let self, let wire, let connection, self.wire === wire else { return false }
            if self.connected, self.soundSupported {
                switch type {
                case .route, .soundReady, .soundFailed, .ping, .pong, .pcm, .timedFrame:
                    return self.soundPacket(type, data, wire)
                default: break
                }
            }
            if self.hosting {
                if type == .rejected,self.outbound != nil,!self.connected {
                    self.stop(self.lang.t("对方拒绝了邀请","Invitation declined"))
                    return false
                }
                if self.connected && type == .keyRequest {
                    self.encoder?.requestKey()
                    return true
                }
                guard !self.connected, type == .hello else { lanLog("host unexpected pkt=\(type)"); return false }
                guard self.mirrorRequest==nil else { return false }
                let withAudio = data.suffix(3) == Data("XA1".utf8)
                guard self.outbound == nil || withAudio == self.soundSupported else { return false }
                self.soundSupported = withAudio
                let hello = withAudio ? Data(data.dropLast(3)) : data
                if self.extending {
                    guard self.outbound?.extending == true, let instance = self.extensionInstance,
                          self.acceptedHello == nil, self.captureSource == nil,
                          let size = ExtensionSize(hello:hello,instance:instance) else { return false }
                    self.acceptedHello = data
                    #if XE_TEST
                    if self.loopbackOnly { return true }
                    #endif
                    self.startExtension(wire,size:size)
                    return true
                }
                guard hello == Data("XM1".utf8) else {
                    wire.receive = nil
                    wire.send(.rejected) { connection.cancel() }
                    return true
                }
                // Only the exact outbound offer has already been approved locally.
                let peer=connection.currentPath?.remoteEndpoint.debugDescription ?? connection.endpoint.debugDescription
                if self.outbound == nil {
                    guard !self.muted(connection) else { return false }
                    self.captureSource = Source()
                }
                guard let source = self.captureSource, source == Source() else {
                    self.endSession(self.displayChanged)
                    return false
                }
                self.acceptedHello = data
                self.mirrorRequest=peer
                if self.outbound != nil {
                    #if XE_TEST
                    if self.loopbackOnly { return true }
                    #endif
                    self.answerMirror(true)
                } else {
                    InvitationNotifications.shared.present(name:peer,lang:self.displayLanguage,requestToView:true,
                        open:{ [weak self,weak wire] in
                            guard let self,let wire,self.wire === wire else {return}
                            self.openHub?()
                        },accept:{ [weak self,weak wire] in
                            guard let self,let wire,self.wire === wire else {return}
                            self.answerMirror(true)
                        },decline:{ [weak self,weak wire] in
                            guard let self,let wire,self.wire === wire else {return}
                            self.answerMirror(false)
                        },ignore:{ [weak self,weak wire] in
                            guard let self,let wire,self.wire === wire else {return}
                            self.ignore(wire,label:self.remoteHost(wire.connection)?.debugDescription ?? peer)
                            self.answerMirror(false)
                        })
                }
                return true
            }
            switch type {
            case .rejected:
                lanLog("client pin rejected")
                self.stop(self.lang.t("对方拒绝了共享","Sharing declined"))
            case .ok where !self.connected:
                if data != self.acceptedHello {
                    self.stop(self.lang.t("对方未确认所选共享方式，请更新两端 XeControl。","Sharing mode was not confirmed. Update both copies of XeControl."))
                    return false
                }
                self.connected = true
                // The echoed XA1 hello guarantees ping/pong even when sound
                // stays local. Leave older, video-only senders untouched.
                if self.soundSupported {
                    wire.linkHealth.monitorPeer { [weak wire] in
                        wire?.send(.ping, LanMediaClock.bytes(LanMediaClock.now))
                    }
                }
                self.viewer = Viewer(mode: self.extending ? "extend" : "mirror")
                self.viewer?.view.chinese = self.displayLanguage == .zh
                self.viewer?.requestKey = { [weak wire] in wire?.send(.keyRequest) }
                self.viewer?.window.delegate = self
            case .parameters:
                self.viewer?.format = videoFormat(data)
                lanLog("client got sps/pps ok=\(self.viewer?.format != nil) bytes=\(data.count)")
                return self.viewer?.format != nil
            case .frame:
                return self.viewer?.display(data) == true
            default:
                lanLog("client unexpected pkt=\(type)")
                return false
            }
            return true
        }
    }

    private func startExtension(_ candidate: Wire, size: ExtensionSize) {
        guard retainCaptureAccess() else { return }
        guard acceptingConnections, !DisplayPreview.shared.blocked, XeLANDesktop.available,
              let hello = acceptedHello else {
            return endSession(lang.t("当前无法扩展屏幕。","Cannot extend the desktop right now."))
        }
        // The bridge refuses pre-existing IDs and returns zero if the owned
        // panel is no longer independent. Pin its UUID before starting capture.
        guard let original = DisplayLayout.state() else {
            return endSession(lang.t("无法确认实体屏布局，已取消扩展。","Cannot verify physical displays. Extension cancelled."))
        }
        guard let screen = XeLANDesktop(width:size.width,height:size.height) else {
            if wire === candidate { endSession(lang.t("无法创建扩展屏。","Could not create an extended display.")) }
            return
        }
        guard wire === candidate else { screen.invalidate(); return }
        desktop = screen
        objectWillChange.send()
        captureMonitor = Task { [weak self, weak candidate] in
            // On Sequoia the creation RPC can precede the online event by
            // more than a second. Wait for this lease, never create another.
            let until = ContinuousClock.now.advanced(by:.seconds(5))
            while !Task.isCancelled {
                guard let self, let candidate, self.wire === candidate, let screen = self.desktop else { return }
                let id = screen.displayID
                if id != kCGNullDirectDisplay, let source = Source(id),
                   let mode = CGDisplayCopyDisplayMode(id),
                   mode.width == Int(size.width), mode.height == Int(size.height),
                   let attached = DisplayLayout.state(attaching:id) {
                    guard self.retainCaptureAccess() else { return }
                    guard !DisplayPreview.shared.blocked, self.acceptingConnections,
                          attached.ids == original.ids
                    else { return self.endSession(self.displayChanged) }
                    // WindowServer may load a different saved desktop for this
                    // combination. Repair only the observed attach transition,
                    // once, for this session. Never reapply over later user edits.
                    if attached != original {
                        let restored = await DisplayLayout.restore(original.layout, replacing:attached.layout,
                                                                   ids:original.ids, attaching:id)
                        guard !Task.isCancelled, self.wire === candidate else { return }
                        lanLog("extension physical restore=\(restored)")
                        guard self.retainCaptureAccess() else { return }
                        guard restored, screen.displayID == id, source == Source(id),
                              self.acceptingConnections, !DisplayPreview.shared.blocked,
                              DisplayLayout.state(attaching:id) == original
                        else { return self.endSession(self.displayChanged) }
                    }
                    self.captureSource = source
                    self.connected = true
                    candidate.send(.ok,hello)
                    Task { await self.capture(candidate) }
                    break
                }
                guard ContinuousClock.now < until else {
                    lanLog("extension registration timeout validated=\(id != 0)")
                    return self.endSession(self.lang.t("扩展屏未就绪，已结束共享。","Extended display did not become ready."))
                }
                do { try await Task.sleep(for:.milliseconds(80)) } catch { return }
            }
        }
    }

    private func monitorCapture(_ candidate: Wire) {
        captureMonitor = Task { [weak self, weak candidate] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
                guard let self, let candidate, self.wire === candidate else { return }
                self.checkCaptureSource()
            }
        }
    }

    private func retainCaptureAccess() -> Bool {
        guard !senderPaused else { endSession(pauseReason(lang)); return false }
        guard CGPreflightScreenCaptureAccess() else {
            captureDenied = true
            endSession(lang.t("录屏权限已关闭。","Screen recording is off."))
            return false
        }
        return true
    }

    @objc private func checkCaptureSource() {
        guard let source = captureSource, !connected || retainCaptureAccess() else { return }
        guard selection.valid else {
            return endSession(lang.t("窗口已关闭、隐藏或选区已变化，共享已结束。",
                                     "Window closed, hidden or region changed. Sharing ended."))
        }
        if extending {
            guard desktop?.displayID == source.id, source.id != CGMainDisplayID(),
                  CGDisplayIsInMirrorSet(source.id) == 0, source == Source(source.id)
            else { return endSession(displayChanged) }
        } else if source != Source() { return endSession(displayChanged) }
    }

    private func capture(_ wire: Wire) async {
        do {
            guard self.wire === wire else {return}
            guard retainCaptureAccess() else { return }
            monitorCapture(wire)
            checkCaptureSource()
            guard self.wire === wire, let id = captureSource?.id else { return }
            var found: (SCDisplay,SCShareableContent)?
            for _ in 0..<15 {
                guard self.wire === wire else { return }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard self.wire === wire else { return }
                if let d = content.displays.first(where: { $0.displayID == id }),
                   (extending ? ExtensionSize(width:d.width,height:d.height) != nil : d.width >= 640 && d.height >= 480) {
                    found = (d,content)
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard let (display,content) = found else {
                throw NSError(domain: "LanDisplay", code: 2, userInfo: [NSLocalizedDescriptionKey: "Display \(id) mode did not activate"])
            }
            checkCaptureSource()
            guard self.wire === wire else { return }
            let mode: String
            switch selection {
            case .screen: mode = extending ? "extend" : "mirror"
            case .window: mode = "window"
            case .region: mode = "region"
            }
            lanLog("capture ready mode=\(mode) \(display.width)x\(display.height)")
            let config = SCStreamConfiguration()
            // H.264 4:2:0 uses even dimensions. Fit the entire source including its last row.
            let backing = CGDisplayCopyDisplayMode(id)
            let size = LanMediaClock.captureSize(width:display.width,height:display.height,
                pixels:backing?.pixelWidth ?? 0,lines:backing?.pixelHeight ?? 0,mirror:!extending)
            config.width = size.width
            config.height = size.height
            config.scalesToFit = true
            config.showsCursor = true
            config.queueDepth = 3
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            let delegate = LanCaptureDelegate()
            delegate.stopped = { [weak self] error in
                guard let self else { return }
                self.captureDenied = LanCaptureDelegate.denied(error, preflight: CGPreflightScreenCaptureAccess())
                self.endSession(self.lang.t("系统已停止录屏，共享已结束。","Screen capture stopped. Sharing ended."))
            }
            captureDelegate = delegate
            let filter = try selection.prepare(content:content,display:display,config:config)
            let stream = SCStream(filter: filter,
                                  configuration: config, delegate: delegate)
            let encoder = Encoder(wire, mode: mode)
            self.encoder = encoder
            self.stream = stream
            do {
                try encoder.configure(stream, width: config.width, height: config.height)
            } catch where !selection.scoped && config.width > display.width {
                config.width = display.width & ~1
                config.height = display.height & ~1
                try await stream.updateConfiguration(config)
                guard self.wire === wire, self.stream === stream else { return }
                checkCaptureSource()
                guard self.wire === wire else { return }
                try encoder.configure(stream, width: config.width, height: config.height)
            }
            try await stream.startCapture()
            guard self.wire === wire else {try? await stream.stopCapture(); return}
            checkCaptureSource()
            guard self.wire === wire else { return }
            lanLog("capture started \(config.width)x\(config.height)")
            if startWithSound { selectSound(.remote) }
        } catch {
            lanLog("capture error code=\((error as NSError).code)")
            if self.wire === wire {
                captureDenied = LanCaptureDelegate.denied(error, preflight: CGPreflightScreenCaptureAccess())
                endSession(error.localizedDescription)
            }
        }
    }
}

@MainActor private final class PeerSelection: ObservableObject {
    static let shared = PeerSelection()
    @Published var endpoint: NWEndpoint?
    var architecture: String?
}

struct InvitationButtons: View {
    let lang: Lang
    var confirmSharing = false
    var ignore: (() -> Void)? = nil
    let answer: (Bool) -> Void
    var body: some View {
        HStack(spacing: 8) {
            if let ignore {
                Button(lang.t("忽略 15 分钟","Ignore 15 min"),action:ignore)
                    .buttonStyle(.link).font(.callout)
                    .help(lang.t("暂不接收此地址的投屏邀请和查看请求，可在多端互联中提前恢复。",
                                 "Mute invitations and viewing requests from this address. Resume early in Connections."))
            }
            Button(lang.t("拒绝","Decline")) { answer(false) }
                .buttonStyle(XeActionButton(primary: false, width: 66))
            Button(confirmSharing ? lang.t("允许此次镜像","Allow this mirror") : lang.t("接受","Accept")) { answer(true) }
                .buttonStyle(XeActionButton(primary: true, width: confirmSharing ? 126 : 76))
        }.fixedSize()
    }
}

struct ScreenInvitationCard: View {
    let lang: Lang
    let offer: LAN.Invitation
    var ignore: (() -> Void)? = nil
    @XePalette private var scheme: ColorScheme
    let answer: (Bool) -> Void
    var body: some View {
        let t = lang.t
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 17, weight: .medium)).foregroundStyle(XeUI.accentInk(scheme))
                .frame(width: 36, height: 36)
                .background(XeUI.brand.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: offer.name).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").foregroundStyle(XeUI.accentInk(scheme))
                    Text(t("本机","This Mac")).fixedSize()
                }.font(.headline)
                Text(offer.extending
                    ? t("将本机用作对方的扩展屏？本机只接收画面。","Use this Mac as their second display? Your screen stays private.")
                    : t("查看对方共享的画面？本机画面不会共享。","View their shared content? Your screen stays private."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            InvitationButtons(lang: lang, ignore: ignore, answer: answer)
        }
        .padding(.horizontal, XeUI.cardPadding).padding(.vertical, 14)
        .xeCardSurface(inset: 0)
        .frame(maxWidth: XeUI.contentMaxWidth)
        .padding(.horizontal, XeUI.pagePadding)
        .frame(maxWidth: .infinity)
        .padding(.bottom, XeUI.cardGap)
    }
}

struct ScreenInvitation: View {
    let lang: Lang
    @ObservedObject private var lan = LAN.shared
    @ObservedObject private var notices = InvitationNotifications.shared
    var body: some View {
        if let offer = lan.invitation, let prompt = notices.prompt, !prompt.requestToView {
            ScreenInvitationCard(lang: lang, offer: offer, ignore: { notices.ignore(prompt.id) }) {
                notices.respond(to:prompt.id,accept:$0)
            }
        }
    }
}

private struct DiscoveryRings:View {
    @XePalette private var scheme:ColorScheme
    var body:some View {
        Canvas { c,s in
            let mid=CGPoint(x:s.width/2,y:112)
            for i in 0...4 {
                let w=300+CGFloat(i)*134, h=w*0.47
                let rect=CGRect(x:mid.x-w/2,y:mid.y-h/2,width:w,height:h)
                c.stroke(Path(ellipseIn:rect),with:.color(.blue.opacity(0.14)),style:StrokeStyle(lineWidth:1,dash:i%2==1 ? [2,6] : []))
            }
            for (dx,dy) in [(-229,-32),(217,58),(-315,86),(164,-47),(300,-75)] {
                let dot=CGRect(x:mid.x+CGFloat(dx),y:mid.y+CGFloat(dy),width:6,height:6)
                c.fill(Path(ellipseIn:dot.insetBy(dx:-4,dy:-4)),with:.color(.blue.opacity(0.08)))
                c.fill(Path(ellipseIn:dot),with:.color(.blue.opacity(0.40)))
            }
        }.background(RadialGradient(colors:[XeUI.shade(scheme,0xddeaff,0x253d60),XeUI.shade(scheme,0xf5f9ff,0x202c3e)],center:UnitPoint(x:0.5,y:0.35),startRadius:0,endRadius:445)).clipped()
    }
}

private struct LanAudioOutput: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let builtIn: Bool

    static func available(current: AudioDeviceID) -> [Self] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size >= stride else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        let devices = ids.prefix(Int(size) / stride).compactMap(read)
        return choices(devices, current: current)
    }

    private static func read(_ id: AudioDeviceID) -> Self? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var alive: UInt32 = 0
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &alive) == noErr, alive == 1 else { return nil }
        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr else { return nil }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB,
             kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort,
             kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire,
             kAudioDeviceTransportTypeAirPlay, kAudioDeviceTransportTypeAVB:
            break
        default:
            return nil
        }
        address.mSelector = kAudioDevicePropertyStreams
        address.mScope = kAudioDevicePropertyScopeOutput
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioStreamID>.stride else { return nil }
        address.mSelector = kAudioObjectPropertyName
        address.mScope = kAudioObjectPropertyScopeGlobal
        var value: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let raw = value?.takeRetainedValue() as String? else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return Self(id: id, name: name, builtIn: transport == kAudioDeviceTransportTypeBuiltIn)
    }

    static func choices(_ devices: [Self], current: AudioDeviceID) -> [Self] {
        let result = devices
        let names = Dictionary(grouping: result, by: { $0.name.lowercased() })
        return result.map { device in
            guard names[device.name.lowercased(), default: []].count > 1 else { return device }
            return Self(id: device.id, name: "\(device.name) · \(device.id)", builtIn: device.builtIn)
        }
    }
}

struct LanDisplayPage: View {
    let lang: Lang
    @ObservedObject private var lan = LAN.shared
    @State private var address = ""
    @State private var showManual = false
    @State private var confirmDirectExit = false
    @ObservedObject private var notices=InvitationNotifications.shared
    @ObservedObject private var selection = PeerSelection.shared
    @State private var history = UserDefaults.standard.stringArray(forKey: "xe.lan.history") ?? []
    @State private var audioOutputs: [LanAudioOutput] = []
    @State private var output: AudioDeviceID = 0
    @State private var audioListener:AudioObjectPropertyListenerBlock?
    @State private var showSound = false
    @State private var hoveringSound = false
    @State private var audioError = false
    @State private var panels = [WiredDisplay.Panel]()
    @State private var panelNames = [UUID:String]()
    @State private var switchingPanel = false
    @State private var panelError = false
    @XePalette private var scheme:ColorScheme

    @discardableResult
    private func connect(_ endpoint: NWEndpoint) -> Bool {
        guard !lan.busy else { return false }
        if case .service = endpoint,!lan.reachable(endpoint) {return false}
        selection.architecture = lan.peerInfo[endpoint]?.architecture
        selection.endpoint = endpoint
        lan.connect(endpoint,lang:lang)
        return true
    }

    private func remember() {
        guard lan.connected, !lan.hosting, let endpoint = selection.endpoint else { return }
        let name = peerNameAndRes(endpoint).0
        history = Array(([name] + history.filter { $0 != name }).prefix(6))
        UserDefaults.standard.set(history, forKey: "xe.lan.history")
    }

    private func updateOutput(_ device: AudioDeviceID? = nil) {
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if var device {
            audioError = AudioObjectSetPropertyData(system, &property, 0, nil, size, &device) != noErr
        }
        var current: AudioDeviceID = 0
        let result = AudioObjectGetPropertyData(system, &property, 0, nil, &size, &current)
        let next = result == noErr ? current : 0
        if output != next { output = next }
    }

    private var manualEndpoint: NWEndpoint? {
        let parts = address.split(separator: ":")
        guard parts.count == 2, let port = NWEndpoint.Port(String(parts[1])), port.rawValue != 0 else { return nil }
        return .hostPort(host: .init(String(parts[0])), port: port)
    }

    private func peerNameAndRes(_ ep: NWEndpoint) -> (String, String) {
        if case .service(let name, _, _, _) = ep {
            let parts = name.components(separatedBy: " · ")
            if parts.count >= 2 {
                return (parts[0], parts.dropFirst().joined(separator: " · "))
            }
            return (name, lang.t("局域网镜像", "LAN Mirroring"))
        }
        return (ep.debugDescription, "TCP")
    }

    private func observeAudio(_ active:Bool) {
        guard active != (audioListener != nil) else {return}
        let block:AudioObjectPropertyListenerBlock=audioListener ?? { _,_ in
            Task { @MainActor in refreshPeripherals() }
        }
        let system=AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultOutputDevice] {
            var address=AudioObjectPropertyAddress(mSelector:selector,mScope:kAudioObjectPropertyScopeGlobal,
                                                   mElement:kAudioObjectPropertyElementMain)
            if active { AudioObjectAddPropertyListenerBlock(system,&address,.main,block) }
            else { AudioObjectRemovePropertyListenerBlock(system,&address,.main,block) }
        }
        audioListener=active ? block : nil
    }

    private func refreshPeripherals() {
        panels = WiredDisplay.panels()
        let names = NSScreen.screens
        for panel in panels {
            if let name = names.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == panel.id
            })?.localizedName { panelNames[panel.uuid] = name }
        }
        let previous = output
        updateOutput()
        let devices = LanAudioOutput.available(current: output)
        if output != previous || devices != audioOutputs { audioError = false }
        if devices != audioOutputs { audioOutputs = devices }
    }

    private var localName: String {
        Host.current().localizedName ?? lang.t("本机", "This Mac")
    }

    private var statusText: String {
        let t = lang.t
        if lan.waitingForNetwork { return t("正在等待网络连接","Waiting for the network") }
        if lan.extending && lan.registeringDesktop { return t("正在准备扩展屏","Preparing the second display") }
        if lan.outbound != nil && !lan.connected && lan.mirrorRequest==nil {return t("等待对方接受","Waiting for acceptance")}
        if lan.mirrorRequest != nil { return t("等待本机批准镜像", "Approve mirroring here") }
        if lan.extending {
            if !lan.connected { return t("正在连接扩展屏","Connecting the second display") }
            return lan.hosting ? t("正在共享扩展桌面","Sharing an extended desktop")
                : t("本机正在用作扩展屏","This Mac is a second display")
        }
        if lan.restoringShare && !lan.connected {return t("正在恢复共享","Restoring sharing")}
        if lan.hosting {
            if lan.connected && lan.selection.scoped {
                return t("正在共享","Sharing ") + lan.selection.label(chinese:lang == .zh)
            }
            return lan.connected ? t("正在共享本机主屏幕", "Sharing this Mac’s main display")
                : t("等待接收端连接", "Waiting for receiver")
        }
        if lan.busy {
            return lan.connected ? t("正在接收镜像", "Receiving mirror")
                : t("等待对方批准镜像", "Waiting for mirror approval")
        }
        return lan.status
    }

    private var sessionActionTitle:String {
        let t=lang.t
        if lan.connected {return t("结束共享","End sharing")}
        if lan.outbound != nil {return t("取消邀请","Cancel invitation")}
        if lan.hosting {return t("关闭直连","Stop direct access")}
        return t("取消连接","Cancel connection")
    }

    private var sortedAudioOutputs: [LanAudioOutput] {
        audioOutputs.sorted { lhs, rhs in
            if lhs.builtIn != rhs.builtIn { return !lhs.builtIn }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    @discardableResult
    private func switchOutput(_ device: AudioDeviceID) -> Bool {
        guard audioOutputs.contains(where:{$0.id==device}),output != device else { return false }
        updateOutput(device)
        audioError = audioError || output != device
        guard !audioError else { return false }
        return true
    }

    private func startHosting() {
        showManual=false
        guard lan.checkSharingPermission(lang) else { return }
        lan.host(lang:lang)
    }

    private var visibility: some View {
        Toggle(lan.browsingEnabled ? lang.t("对附近设备可见","Visible to nearby devices")
                                   : lang.t("发现并设为可见","Discover and be visible"),
               isOn:Binding(get:{lan.visibleToPeers},set:{lan.setVisible($0)}))
            .toggleStyle(.switch).controlSize(.small).font(.callout)
            .help(lang.t("关闭后，其他设备将看不到本机。已建立的共享继续运行。","Hide this Mac from other devices without ending the current session."))
    }

    private var speakerButton: some View {
        let t = lang.t
        let active = lan.connected && lan.soundMode != .local
        let notice = !lan.soundNotice.isEmpty || audioError
        let destination = audioOutputs.first(where:{ $0.id == output })?.name ?? t("系统默认","System default")
        let title: String
        if !lan.connected || !lan.hosting { title = t("声音","Sound") }
        else {
            switch lan.soundMode {
            case .local: title = t("本机","Local")
            case .remote: title = t("接收端","Receiver")
            case .both: title = t("两端","Both")
            }
        }
        return Button {
            refreshPeripherals()
            showSound.toggle()
        } label: {
            HStack(spacing:6) {
                Image(systemName:notice ? "exclamationmark.triangle.fill" : "speaker.wave.2.fill")
                    .font(.system(size:13,weight:.semibold))
                    .foregroundStyle(notice ? Color.orange : XeUI.accentInk(scheme))
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)
            }
            .fixedSize().padding(.horizontal,12).frame(height:34)
            .background(XeUI.brand.opacity(active ? 0.15 : (hoveringSound ? 0.07 : 0)),in:Capsule())
            .background(.regularMaterial,in:Capsule())
            .overlay { Capsule().strokeBorder(XeUI.brand.opacity(hoveringSound || showSound ? 0.44 : 0.17)) }
            .shadow(color:.black.opacity(0.06),radius:2,y:1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hoveringSound = $0 }
        .accessibilityLabel(Text(t("声音管理","Sound controls")))
        .accessibilityValue(Text(title + " · " + destination))
        .help(!lan.soundNotice.isEmpty ? lan.soundNotice : t("声音管理 · ","Sound controls · ")+destination)
        .popover(isPresented:$showSound, arrowEdge:.bottom) { soundPanel }
    }

    private var soundPanel: some View {
        let t = lang.t
        let outputs = sortedAudioOutputs
        return VStack(alignment:.leading,spacing:10) {
            Label(t("本机声音输出","Mac sound output"),systemImage:"speaker.wave.2").font(.headline)
            ScrollView {
                VStack(spacing:2) {
                    ForEach(outputs) { device in
                        let selected = output == device.id
                        Button {
                            if !selected { _ = switchOutput(device.id) }
                        } label: {
                            HStack(spacing:8) {
                                Image(systemName:"checkmark")
                                    .font(.callout.weight(.semibold)).foregroundStyle(XeUI.accentInk(scheme))
                                    .opacity(selected ? 1 : 0).frame(width:14)
                                Text(verbatim:device.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:0)
                            }.padding(.horizontal,8).frame(height:29).contentShape(Rectangle())
                                .background(XeUI.brand.opacity(selected ? 0.10 : 0),in:RoundedRectangle(cornerRadius:7))
                        }.buttonStyle(.plain).disabled(switchingPanel)
                            .accessibilityLabel(Text(verbatim:device.name))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }.frame(height:CGFloat(min(6,outputs.count))*31)
            if !outputs.contains(where: { $0.id == output }) {
                Text(t("当前使用系统默认输出","Using system default output")).font(.caption).foregroundStyle(.secondary)
            }
            if audioError {
                Text(t("无法切换输出，请检查设备连接。","Cannot switch output. Check the connection."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if lan.connected && lan.hosting {
                Divider()
                Text(t("投屏声音","Shared audio")).font(.headline)
                if lan.soundSupported {
                    Text(t("共享所有应用的系统声音，不含麦克风。","Shares system sound from all apps, excluding your microphone."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(t("共享声音","Shared audio"), selection:Binding(
                    get:{lan.soundMode}, set:{lan.selectSound($0)}
                )) {
                    Text(t("本机","This Mac")).tag(LanSoundMode.local)
                    Text(t("接收端","Receiver")).tag(LanSoundMode.remote)
                    Text(t("两端","Both")).tag(LanSoundMode.both)
                }
                .labelsHidden().pickerStyle(.segmented)
                .controlSize(.small)
                .disabled(!lan.soundSupported)
                if !lan.soundNotice.isEmpty {
                    Text(lan.soundNotice).font(.caption).foregroundStyle(.orange)
                } else if !lan.soundSupported {
                    Text(t("接收端不支持共享声音","Receiver does not support shared audio"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(16).frame(width:274)
    }

    private var localHero: some View {
        let t = lang.t
        return VStack(spacing:12) {
            MacPortrait(notebook:isNotebookMac,width:isNotebookMac ? 246 : 202)
            VStack(spacing:4) {
                Text(XeHost.current.isIntel ? localName : MachineInfo.model)
                    .font(.system(size:20,weight:.semibold)).lineLimit(1).help(localName)
                Text(t("本机","This Mac")+"   ·   "+sys("machdep.cpu.brand_string")).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top,54).padding(.bottom,18)
        .background { DiscoveryRings() }
        .overlay(alignment:.topTrailing) {
            HStack(spacing:8) {
                speakerButton
                visibility.padding(.horizontal,11).frame(height:34)
                    .background(.regularMaterial,in:Capsule())
                    .overlay { Capsule().strokeBorder(Color.primary.opacity(0.07)) }
            }.padding(14)
        }
    }

    private var sessionScope: String {
        let t = lang.t
        if lan.hosting {
            if lan.extending {
                return t("只共享扩展桌面。将窗口拖到扩展屏即可展示，断开后扩展屏会移除。",
                         "Only the extended desktop is shared. Drag windows there to show them. Disconnect to remove it.")
            }
            if lan.directAccess && !lan.connected && lan.mirrorRequest == nil {
                return t("每次镜像主屏幕都需你同意。","Each request to mirror your main display needs your approval.")
            }
            if lan.selection.scoped { return lan.selection.label(chinese:lang == .zh) }
            return t("对方将看到整个主屏幕，包括通知。","The other Mac can see your entire main display, including notifications.")
        }
        return t("双击切换全屏，右键调整画中画、置顶或缩放。","Double-click for full screen. Right-click for picture in picture, pinning or scaling.")
    }

    private var activeTile: (name:String, direct:NWEndpoint?)? {
        guard lan.busy, lan.mirrorRequest == nil else { return nil }
        let selected = lan.hosting ? nil : selection.endpoint
        let name = lan.outbound?.name ?? lan.sessionPeer ?? selected.map { peerNameAndRes($0).0 }
        guard let name else { return nil }
        if let selected {
            return lan.peers.contains(selected) ? (peerNameAndRes(selected).0, selected) : nil
        }
        if let direct = lan.peers.first(where: {
            peerNameAndRes($0).0 == name && lan.offerTarget(name,direct:$0) != nil
        }) { return (name, direct) }
        if onlineStandbyPeers.contains(name) { return (name, nil) }
        guard let direct = lan.peers.first(where: { peerNameAndRes($0).0 == name }) else { return nil }
        return (name, direct)
    }

    private var sessionAction: some View {
        Button(role:.destructive) {
            if lan.connected && lan.directAccess && !lan.stopDirectAfterSharing {
                confirmDirectExit = true
            } else if lan.connected || lan.outbound != nil {
                lan.endSession()
            } else {
                lan.stop()
            }
        } label: {
            Text(sessionActionTitle).frame(maxWidth:.infinity,minHeight:32)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Color.red, in: RoundedRectangle(cornerRadius:8))
        .confirmationDialog(lang.t("结束共享后保留兼容直连？","Keep direct access after sharing?"),
                            isPresented:$confirmDirectExit, titleVisibility:.visible) {
            Button(lang.t("结束共享并关闭直连","End sharing and turn off direct access"), role:.destructive) {
                if lan.directAccess { lan.stop() }
            }
            Button(lang.t("结束共享，继续等待连接","End sharing and keep listening")) {
                if lan.connected && lan.directAccess { lan.endSession() }
            }
            Button(lang.t("取消","Cancel"),role:.cancel) {}
        } message: {
            Text(lang.t("保留直连时，同一网络的设备仍可请求镜像。每次都需你同意。",
                        "Devices on this network can still request mirroring. Each request needs your approval."))
        }
    }

    private var sessionControls: some View {
        let t = lang.t
        return VStack(alignment: .leading, spacing: 10) {
            if activeTile == nil {
                Text(statusText).font(.headline)
                if let remote = lan.outbound?.name ?? lan.mirrorRequest ?? lan.sessionPeer {
                    Text(verbatim:remote).lineLimit(1).truncationMode(.middle)
                }
                if lan.mirrorRequest == nil || notices.prompt?.requestToView != true { sessionAction }
            }
            Text(sessionScope).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            if lan.mirrorRequest != nil, let prompt = notices.prompt, prompt.requestToView {
                InvitationButtons(lang: lang, confirmSharing: true, ignore: {
                    InvitationNotifications.shared.ignore(prompt.id)
                }) { InvitationNotifications.shared.respond(to:prompt.id,accept:$0) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if lan.directAccess {
                Divider()
                VStack(alignment:.leading,spacing:6) {
                    Text(t("兼容直连已开启","Direct access is on")).fontWeight(.medium)
                    Toggle(t("共享结束时自动关闭直连","Turn off direct access when sharing ends"),
                           isOn:$lan.stopDirectAfterSharing)
                    if !lan.stopDirectAfterSharing {
                        Text(t("结束共享或离开此页后，本机仍会等待连接。","This Mac keeps listening after sharing ends or you leave this page."))
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    if !lan.connected { Text(lan.status).monospacedDigit().textSelection(.enabled) }
                    if lan.connected {
                        Button(t("结束并关闭直连","End and turn off direct access"),role:.destructive) { lan.stop() }
                            .buttonStyle(.link)
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(14).background(XeUI.brand.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .padding(.top, 14)
    }

    private var discoveryStatus:String {
        if lan.discoveryIssue {return lang.t("发现设备失败","Discovery unavailable")}
        if !lan.discoveryReady {return lang.t("正在搜索设备","Looking for devices")}
        return lan.visibleToPeers ? lang.t("常驻发现已开启","Discovery active") : lang.t("本机已隐藏","This Mac is hidden")
    }

    private var deviceBand: some View {
        let t = lang.t
        let standby = onlineStandbyPeers
        let empty = lan.peers.isEmpty && standby.isEmpty && panels.isEmpty
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:18) {
                Text(t("附近设备","Nearby devices")).font(.system(size:15,weight:.semibold))
                Text(String(lan.peers.count+standby.count+panels.count))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.10), in: Capsule())
                Spacer()
                Button {
                    showManual.toggle()
                } label: { Label(t("手动连接","Connect manually"),systemImage:"plus") }
                    .popover(isPresented:$showManual) { connectionOptions.frame(width:360) }
                    .disabled(lan.busy)
            }.buttonStyle(.link).tint(XeUI.accentInk(scheme))
            ForEach(lan.quietPeers) { peer in
                HStack(spacing: 8) {
                    Image(systemName:"bell.slash")
                    Text(verbatim:peer.label).lineLimit(1).truncationMode(.middle)
                    TimelineView(.periodic(from:.now,by:15)) { _ in
                        let minutes = max(1, (ContinuousClock.now.duration(to:peer.until).components.seconds + 59) / 60)
                        Text(t("已忽略，剩余约 \(minutes) 分钟","Muted for ~\(minutes) more min"))
                    }
                    Spacer(minLength: 4)
                    Button(t("恢复接收","Unmute")) { lan.resumeInvitations(from:peer.id) }.buttonStyle(.link)
                }.font(.callout).foregroundStyle(.secondary)
            }
            if lan.discoveryIssue {
                Text(t("无法发现附近的 Mac。请检查局域网连接和本地网络权限后重试。",
                       "Could not discover Macs. Check the network and Local Network permission, then retry."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if !lan.browsingEnabled {
                VStack(alignment:.leading,spacing:9) {
                    Text(t("打开上方「发现并设为可见」，即可查找同一网络的 Mac，并向它们显示本机名称。",
                           "Turn on “Discover and be visible” above to find Macs on this network and show them this Mac’s name."))
                    Text(t("每次共享都需确认。只有发送画面时才需要录屏权限。",
                           "Each request needs approval. Only sending video requires screen recording access."))
                        .foregroundStyle(.secondary)
                }.font(.callout).fixedSize(horizontal:false,vertical:true)
            } else if empty {
                VStack(spacing:9) {
                    Image(systemName:"antenna.radiowaves.left.and.right").font(.system(size:28)).foregroundStyle(XeUI.accentInk(scheme))
                    Text(lan.discoveryReady && !lan.refreshing && !lan.discoveryIssue
                         ? t("暂未发现附近设备","No nearby devices yet") : discoveryStatus).fontWeight(.medium)
                    Text(t("在同一网络的另一台 Mac 打开 XeControl 并设为可见。","Set another Mac on this network to visible in XeControl."))
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,minHeight:132)
            }
            if lan.discoveryIssue {
                HStack(spacing: 16) {
                    Button(t("本地网络设置","Local Network settings")) {
                        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button {
                        refreshPeripherals()
                        lan.rescan()
                    } label: {
                        Label(t("重新搜索","Scan again"),systemImage:"arrow.clockwise")
                    }.disabled(lan.refreshing)
                }.buttonStyle(.link)
            }
            if !empty {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:168),spacing:10,alignment:.top)],spacing:10) {
                        ForEach(lan.peers, id: \.self) { endpoint in
                            peerTile(endpoint)
                        }
                        ForEach(standby, id: \.self) { name in
                            standbyTile(name)
                        }
                        ForEach(panels) { panel in wiredTile(panel) }
                }
            }
            if panelError {
                Text(t("未能确认屏幕模式或恢复原排列，请检查系统显示器设置。","Could not verify the display mode or restore the layout. Check Displays in System Settings."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func peerTile(_ endpoint:NWEndpoint)->some View {
        let name = peerNameAndRes(endpoint).0
        return macTile(name, direct: endpoint)
    }

    private func standbyTile(_ name:String)->some View {
        macTile(name, direct: nil)
    }

    private func macTile(_ name:String, direct:NWEndpoint?) -> some View {
        let t = lang.t
        let target = lan.offerTarget(name,direct:direct)
        let reachable = direct.map { lan.reachable($0) } ?? false
        let detail = target != nil ? t("在线","Online") :
            (reachable ? t("接收对方画面 · 直连","Receive · Direct access") : t("暂不可邀请","Unavailable"))
        let info = direct.flatMap { lan.peerInfo[$0] }
        let standby = direct == nil || (info != nil && target != nil) ? lan.standbyInfo[name] : nil
        let architecture = info?.architecture ?? standby?.architecture
        let kind = info?.kind ?? standby?.kind ?? LanMacKind.legacy(name)
        let details = [architecture,detail].compactMap { $0 }.joined(separator:" · ")
        let active = activeTile
        let current = active?.name == name && active?.direct == direct
        let enabled = !lan.busy && !switchingPanel && lan.invitation == nil
        let canExtend = target != nil && lan.canExtend(to:name)
        return VStack(spacing:8) {
            device(name:name,detail:current ? statusText : details,accent:current) {
                MacPortrait(notebook:kind == .notebook,width:104)
            }
            if current {
                sessionAction.accessibilityLabel(Text(sessionActionTitle + " · " + name)).help(sessionScope)
            } else {
                HStack(spacing:2) {
                    shareTab(t("镜像","Mirror"), name:name) {
                        if let target { lan.sendApprovedOffer(to:name,target:target,lang:lang) }
                    }.disabled(target == nil)
                    shareTab(t("扩展","Extend"), name:name) {
                        if let target { lan.sendApprovedOffer(to:name,target:target,lang:lang,extending:true) }
                    }.disabled(!canExtend)
                }
                .padding(3)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius:9))
                .disabled(!enabled)
                if let direct, reachable {
                    Button(t("请求镜像对方主屏幕","Request their main screen")) {
                        guard lan.reachable(direct), lan.peerInfo[direct]?.instance == info?.instance else { return }
                        _ = connect(direct)
                    }
                        .buttonStyle(.link).font(.caption).disabled(!enabled)
                        .accessibilityLabel(Text(t("请求镜像","Request screen") + " · " + name))
                }
            }
        }
        .padding(10).frame(maxWidth:.infinity)
        .background(current ? XeUI.brand.opacity(0.09) : Color.primary.opacity(0.026), in: RoundedRectangle(cornerRadius:14))
        .overlay { RoundedRectangle(cornerRadius:14).strokeBorder(current ? XeUI.brand.opacity(0.4) : Color.primary.opacity(0.065)) }
        .accessibilityElement(children:.contain)
        .accessibilityLabel(Text(verbatim:name))
    }

    private func shareTab(_ title:String,name:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(title).font(.callout.weight(.medium)).frame(maxWidth:.infinity,minHeight:26)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius:6))
        }
        .buttonStyle(.plain)
        .foregroundStyle(XeUI.accentInk(scheme))
        .accessibilityLabel(Text(title + " · " + name))
    }

    private func device<V:View>(name:String,detail:String,accent:Bool,@ViewBuilder art:()->V)->some View {
        VStack(spacing:6) {
            art().frame(height:78)
            Text(verbatim:name).lineLimit(1).truncationMode(.middle)
                .font(.system(size:13,weight:.semibold))
            Text(detail).font(.system(size:11)).foregroundStyle(accent ? Color.accentColor : .secondary)
                .lineLimit(2).multilineTextAlignment(.center).frame(height:28)
        }.help(name + " · " + detail)
    }

    private func wiredTile(_ panel: WiredDisplay.Panel) -> some View {
        let t = lang.t
        let name = panelNames[panel.uuid] ?? t("外接显示器","External display")
        let detail = panel.mirrored ? t("镜像主屏幕","Mirroring main display") :
            t("扩展屏","Extended display") + " · \(panel.width) × \(panel.height)"
        return VStack(spacing:8) {
            device(name:name,detail:detail,accent:false) {
                MacPortrait(notebook:false,width:104)
            }
            HStack(spacing:2) {
                ForEach([true,false],id:\.self) { mirror in
                    let selected = panel.mirrored == mirror
                    let title = mirror ? t("镜像","Mirror") : t("扩展","Extend")
                    Button {
                        guard !selected, !switchingPanel, !lan.busy, !DisplayPreview.shared.blocked,
                              !RenderIncident.recoveringNow() else { return }
                        switchingPanel = true
                        panelError = false
                        DisplayPreview.shared.sceneActive = true
                        updateOutput()
                        let original = audioOutputs.first { $0.id == output }
                        Task { @MainActor in
                            defer {
                                switchingPanel = false
                                DisplayPreview.shared.sceneActive = false
                            }
                            panelError = !(await WiredDisplay.change(panel,mirror:mirror))
                            // HDMI re-registration can steal the system output.
                            try? await Task.sleep(for:.milliseconds(650))
                            refreshPeripherals()
                            if let original, output != original.id, audioOutputs.contains(original) {
                                _ = switchOutput(original.id)
                            }
                            lanLog("wired mirror=\(mirror) verified=\(!panelError) outputRestored=\(original?.id == output)")
                        }
                    } label: {
                        Text(title).font(.callout.weight(.medium)).frame(maxWidth:.infinity,minHeight:26)
                            .foregroundStyle(selected ? Color.white : XeUI.accentInk(scheme))
                            .background(selected ? XeUI.brand : .clear,in:RoundedRectangle(cornerRadius:6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(Text(title + " · " + name))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(3).background(Color.secondary.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
                .disabled(switchingPanel || lan.busy || lan.invitation != nil || DisplayPreview.shared.blocked)
        }.padding(10).frame(maxWidth:.infinity)
            .background(Color.primary.opacity(0.026),in:RoundedRectangle(cornerRadius:14))
            .overlay { RoundedRectangle(cornerRadius:14).strokeBorder(Color.primary.opacity(0.065)) }
    }

    private var connectionOptions: some View {
        let t = lang.t
        return VStack(alignment: .leading, spacing: 4) {
            Group {
                VStack(alignment: .leading, spacing: 8) {
                    Label(t("对方 → 本机","Other Mac → This Mac"), systemImage:"arrow.down.left.square")
                        .font(.headline)
                    Text(t("输入共享 Mac 的 IP 地址和端口。", "Enter the sharing Mac’s IP address and port."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(t("镜像主屏幕需对方同意。", "Mirroring requires approval on the other Mac."))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField(t("IP:端口", "IP:port"), text: $address)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { connectManually() }
                            .accessibilityLabel(Text(t("IP 地址和端口", "IP address and port")))
                        Button(t("连接", "Connect")) { connectManually() }
                            .disabled(manualEndpoint == nil)
                    }
                }
                .padding(.top, 8)
            }
            if lan.visibleToPeers {
                Divider().padding(.vertical,8)
                Label(t("本机 → 对方 · 旧版兼容","This Mac → Other Mac · Legacy"),systemImage:"arrow.up.right.square")
                    .font(.headline)
                Text(t("仅在可信网络开启。每次镜像都需你同意。离开此页不会关闭直连。",
                       "Use only on a trusted network. Each mirror request needs approval. Leaving this page keeps direct access on."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Toggle(t("共享结束时自动关闭直连","Turn off direct access when sharing ends"),
                       isOn:$lan.stopDirectAfterSharing)
                Button(t("开启兼容直连","Allow direct access")) { startHosting() }.buttonStyle(.bordered).padding(.top, 4)
            }
            if !offlineHistory.isEmpty {
                Divider().padding(.vertical, 4)
                DisclosureGroup(t("最近使用 · 离线", "Recent · Offline")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(offlineHistory, id: \.self) { name in
                            Text(name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private func connectManually() {
        guard let endpoint = manualEndpoint else { return }
        showManual = false
        connect(endpoint)
    }

    var body: some View {
        XePage {
            XePair(leading:695,trailing:405) {
                VStack(spacing:0) {
                    localHero
                    if lan.busy && (activeTile == nil || lan.directAccess) { sessionControls.padding(.horizontal,XeUI.cardPadding) }
                    deviceBand.padding(.horizontal,XeUI.cardPadding).padding(.vertical,18)
                }.xeCardSurface(inset:0)
                ContinuityCard(lang:lang).id("continuity")
            }
            if notices.denied && lan.visibleToPeers {
                HStack {
                    Label(lang.t("系统通知未开启，邀请只在应用内显示。","Notifications are off. Invitations appear in XeControl."),systemImage:"bell.slash")
                        .foregroundStyle(.secondary)
                    Button(lang.t("通知设置","Notification settings")) {notices.openSettings()}.buttonStyle(.link)
                }.tint(XeUI.accentInk(scheme)).padding(.horizontal,XeUI.cardPadding)
            }
            if lan.captureDenied {
                HStack {
                    Label(lang.t("共享需要录屏权限。允许后按系统提示重新打开应用，再选择设备。",
                                 "Allow screen recording to share. Reopen if prompted, then choose the device again."),
                          systemImage:"rectangle.slash").foregroundStyle(.secondary)
                    Button(lang.t("录屏设置","Recording settings")) { lan.openCaptureSettings() }
                        .buttonStyle(.link).fixedSize()
                }.tint(XeUI.accentInk(scheme)).padding(.horizontal,XeUI.cardPadding)
            } else if !lan.status.isEmpty && !lan.busy { Text(lan.status).foregroundStyle(.secondary) }
        }
        .onAppear {
            remember()
            notices.start()
            lan.browse()
            observeAudio(true)
            refreshPeripherals()
        }
        .onDisappear {observeAudio(false)}
        .onChange(of: lan.connected) { _, connected in if connected { remember() } }
        .onChange(of:lan.busy) { _,busy in
            showManual=false
            if !busy {selection.endpoint=nil}
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refreshPeripherals() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPeripherals() }
    }

    private var onlineStandbyPeers: [String] {
        let combined = Set(lan.peers.compactMap { endpoint -> String? in
            let name = peerNameAndRes(endpoint).0
            return lan.offerTarget(name,direct:endpoint) == nil ? nil : name
        })
        return lan.standbyPeers.filter { !combined.contains($0) }
    }

    private var offlineHistory: [String] {
        let onlineNames = Set(lan.peers.map { peerNameAndRes($0).0 } + lan.standbyPeers)
        return history.filter { !onlineNames.contains($0) }
    }

    private var isNotebookMac: Bool { LAN.localKind == .notebook }
}
#endif
