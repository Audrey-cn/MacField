import AppKit
import Combine
import CryptoKit

// During a failed CFL wake the scan region switches to the HiDPI backing
// dimensions, but FB0 keeps submitting native surfaces. Either size alone is
// valid. Require the ordered transition and repeated, incompatible flips.
enum WakeScan {
    static let predicate = #"process == "kernel" AND senderImagePath ENDSWITH "AppleIntelCFLGraphicsFramebuffer" AND (eventMessage CONTAINS "getScanRegionInfo" OR eventMessage CONTAINS "Flipping display" OR eventMessage CONTAINS "Source: (" OR eventMessage CONTAINS "Fitter: (")"#

    static func mismatch(_ log: String, native: DisplayResolution.Size, pixels: DisplayResolution.Size) -> Bool {
        guard pixels.width > native.width, pixels.height > native.height else { return false }
        let scan = "(idx:0) vramOffset:0 / Mirrored:0 / hA:\(native.width) vA:\(native.height) hS:\(pixels.width) vS:\(pixels.height) / hI:0 vI:0 / "
        let old = scan + "activeWidth:\(native.width) activeHeight:\(native.height)"
        let new = scan + "activeWidth:\(pixels.width) activeHeight:\(pixels.height)"
        let flip = "FB0: Flipping display with wsaa 1 flipped from \(native.width) x \(native.height) -> \(native.width) x \(native.height) on "
        var phase = 0, count = 0
        for line in log.split(separator: "\n") where line.contains("(AppleIntelCFLGraphicsFramebuffer)") {
            if line.contains("getScanRegionInfo") {
                if phase == 3 && line.hasSuffix(new) { phase = 4 }
                else { phase = line.hasSuffix(old) ? 1 : 0 }
                count = 0
            } else if line.contains("Source: (") {
                phase = phase == 1 && line.hasSuffix("Source: (\(pixels.width), \(pixels.height))") ? 2 : 0
            } else if line.contains("Fitter: (") {
                phase = phase == 2 && line.hasSuffix("Fitter: (\(native.width), \(native.height))") ? 3 : 0
            } else if phase == 4 && line.contains("Flipping display") {
                guard line.contains(flip), line.hasSuffix("stride \(native.width * 4)") else { return false }
                count += 1
            }
        }
        return phase == 4 && count >= 3
    }
}

/// One preview for the whole application, independent of the visible pane.
/// Unconfirmed session previews are restored on timeout and orderly quit.
@MainActor
final class DisplayPreview: NSObject, ObservableObject {
    typealias Listing = DisplayResolution.ScreenListing
    typealias Choice = DisplayResolution.ModeChoice
    typealias Size = DisplayResolution.Size
    typealias ID = CGDirectDisplayID
    static let shared: DisplayPreview = {
        var backend = Backend.live
        #if XE_GUI && XE_CONTROL && !XE_TEST
        if let boot = UUID(uuidString:sys("kern.bootsessionuuid")) {
            let name = Bundle.main.bundleIdentifier == "local.xecontrol.dashboard" ? "XeControl" : "XeControlDev"
            backend.journal = Journal(directory:URL.applicationSupportDirectory.appending(path:name + "/Display"),boot:boot)
            backend.physical = { id in
                guard let outputs = DisplayResolution.online(), outputs.count == 1, outputs[0].id == id else { return false }
                return DisplayResolution.physical(outputs[0],in:outputs)
            }
        }
        #endif
        let preview = DisplayPreview(backend:backend)
        // AppKit can coalesce a remove/add pair into one unchanged snapshot.
        // Never call CoreDisplay or mutate the controller on the CG callback thread.
        CGDisplayRegisterReconfigurationCallback({ id, flags, _ in
            guard flags.contains(.removeFlag) || flags.contains(.disabledFlag) else { return }
            let event = ContinuousClock.now
            Task { @MainActor in
                DisplayPreview.shared.detached(id,at:event)
                #if XE_GUI && XE_CONTROL
                DisplayScenes.shared.detached(id,at:event)
                #endif
            }
        },nil)
        return preview
    }()

    /// Use the same transaction and timeout logic with a scripted, display-free backend in tests.
    @MainActor struct Backend {
        var screens: () -> [Listing]
        var apply: (ID, Choice, Bool) -> Result<Void, DisplayResolution.SwitchError>
        var restorePair: (([Listing]) -> Result<Void, DisplayResolution.SwitchError>)? = nil
        var canRestorePair: ([Listing]) -> Bool = { _ in true }
        var now: () -> ContinuousClock.Instant = { .now }
        var requiresStableReadback = false
        var displayIdentity: (ID) -> String? = { _ in nil }
        var restartReports: () -> Set<String>? = { [] }
        var recovering: () -> Bool = { false }
        var edid: (ID) -> Data? = { _ in nil }
        var journal: Journal?
        var physical: (ID) -> Bool = { _ in false }
        static let live = Backend(
            screens: DisplayResolution.listScreens,
            apply: DisplayResolution.apply, restorePair: { DisplayResolution.applyPair($0,permanent:false) },
            canRestorePair: DisplayResolution.canRestorePair,
            requiresStableReadback: true,
            displayIdentity: { display in
                guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
                return CFUUIDCreateString(nil,uuid) as String
            }, restartReports: {
                #if arch(x86_64)
                let folder = "/Library/Logs/DiagnosticReports"
                guard let names = try? FileManager.default.contentsOfDirectory(atPath:folder) else { return nil }
                return Set(names.filter { $0.hasSuffix(".gpuRestart") })
                #else
                return []
                #endif
            }, recovering: RenderIncident.recoveringNow, edid: { id in
                #if XE_GUI
                return VolumeDisplay.current(id)?.edid
                #else
                return nil
                #endif
            })
    }

    // A second app instance must never claim a preview whose timer is still alive.
    // The kernel releases the lock on exit. Only a timestamp and digest survive.
    struct Journal {
        let directory: URL
        let boot: UUID
        var ticks: () -> UInt64 = { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
        func openEntry() -> FileHandle? {
            do { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                        attributes:[.posixPermissions:0o700]) } catch { return nil }
            let fd = open(directory.appending(path:"preview-v1").path,
                          O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC,0o600)
            guard fd >= 0 else { return nil }
            var st = stat()
            guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
                  st.st_nlink == 1, st.st_mode & 0o077 == 0 else { close(fd); return nil }
            return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        }
    }
    private var entry: FileHandle?
    private var relaunchedMode: Choice?
    private func discardEntry() {
        if let entry { try? entry.truncate(atOffset:0); try? entry.close() }
        entry = nil
    }
    private func receipt(_ journal: Journal, _ started: UInt64, _ screen: Listing, _ original: Choice,
                         _ trial: Choice, _ reports: Set<String>) -> Data {
        let fields = [journal.boot.uuidString,String(started),screen.panelUUID?.uuidString ?? "",
                      screen.vendorHex,screen.modelHex,String(screen.serial),String(screen.isBuiltin),screen.native.id,
                      original.id,String(original.modeID),trial.id,String(trial.modeID),
                      previewEDID?.base64EncodedString() ?? ""] + reports.sorted()
        var data = withUnsafeBytes(of:started.littleEndian) { Data($0) }
        data.append(contentsOf:SHA256.hash(data:Data(fields.joined(separator:"\0").utf8)))
        return data
    }
    private func record(_ tx: Transaction, reports: Set<String>) -> Bool {
        guard let journal = backend.journal, tx.independentCount == 1, let old = tx.baseline.current,
              tx.baseline.panelUUID != nil, backend.physical(tx.baseline.id) else { return true }
        guard let file = journal.openEntry() else { return false }
        entry = file
        do {
            try file.truncate(atOffset:0)
            try file.write(contentsOf:receipt(journal,journal.ticks(),tx.baseline,old,tx.direct,reports))
            return true
        } catch { discardEntry(); return false }
    }
    private func resumeInterrupted() {
        guard let journal = backend.journal, let file = journal.openEntry() else { return }
        entry = file
        defer { if relaunchedMode == nil { discardEntry() } }
        guard let bytes = try? file.read(upToCount:41), bytes.count == 40 else { return }
        let start = UInt64(littleEndian:bytes.withUnsafeBytes { $0.loadUnaligned(as:UInt64.self) })
        let resumedAt = backend.now()
        let age = journal.ticks() &- start
        guard age < 90_000_000_000, !backend.recovering(), let reports = backend.restartReports() else { return }
        let screens = backend.screens()
        guard screens.count == 1, let screen = screens.first, screen.role == .independent, !screen.mirrored,
              screen.canReselectCurrent, screen.panelUUID != nil, identities(screens) != nil,
              backend.physical(screen.id), let trial = screen.current else { return }
        previewEDID = backend.edid(screen.id)
        guard let old = screen.choices.first(where:{
            $0.safe && $0.id != trial.id && receipt(journal,start,screen,$0,trial,reports) == bytes
        }) else { return }
        reportsBeforePreview = reports
        previewStarted = resumedAt
        relaunchedMode = old
        let tx = Transaction(baseline:screen,requested:trial.size,direct:trial,originalGroup:[],independentCount:1)
        awaitReconnect(tx,until:resumedAt.advanced(by:.nanoseconds(Int64(90_000_000_000 - age))))
    }

    struct Transaction {
        let baseline: Listing
        let requested: Size
        let direct: Choice
        let originalGroup: [Listing]
        var companion: Listing? = nil
        var independentCount: Int? = nil
        var initialReset: Choice? = nil

        static func matches(_ mode: Choice?, _ expected: Choice?) -> Bool {
            guard let mode, let expected else { return false }
            return mode.id == expected.id && mode.modeID == expected.modeID
        }

        func companionUnchanged(_ screens: [Listing]) -> Bool {
            if let independentCount, screens.count != independentCount { return false }
            guard let companion else { return true }
            return screens.contains { $0.samePanel(as: companion) && $0.role == .independent &&
                !$0.mirrored && Self.matches($0.current, companion.current) }
        }

        private func physical(_ screens: [Listing]) -> Listing? {
            screens.first { $0.samePanel(as: baseline) }
        }
        // A hot-plug can preserve the source, mode and every display number
        // while replacing a follower. Keep panel identity in memory only.
        static func followers(of display: Listing, in screens: [Listing]) -> [Listing]? {
            let group = screens.filter { $0.mirrorSource == display.id }.sorted { $0.id < $1.id }
            if display.role == .independent { return group.isEmpty ? [] : nil }
            func identifiable(_ panel: Listing) -> Bool {
                panel.isBuiltin || panel.serial != 0 || (panel.vendorHex != "0" && panel.modelHex != "0")
            }
            guard display.role == .source, display.mirrored, identifiable(display), !group.isEmpty,
                  Set(group.map(\.id)).count == group.count,
                  group.allSatisfy({ $0.role == .follower && $0.follows && $0.mirrored && identifiable($0) })
            else { return nil }
            return group
        }
        fileprivate func unchangedGroup(_ display: Listing, _ screens: [Listing]) -> Bool {
            guard display.editable, display.role == baseline.role, display.mirrored == baseline.mirrored,
                  let group = Self.followers(of: display, in: screens),
                  group.count == originalGroup.count else { return false }
            return zip(group, originalGroup).allSatisfy { $0.samePanel(as: $1) }
        }
        func restored(_ screens: [Listing]) -> Bool {
            guard companionUnchanged(screens), let display = physical(screens), unchangedGroup(display, screens) else { return false }
            return display.current?.modeID == baseline.current?.modeID && display.current?.id == baseline.current?.id
        }
        func verified(_ screens: [Listing]) -> Bool {
            guard let display = physical(screens), companionUnchanged(screens) else { return false }
            // Native/default annotations can change with the mode list. The
            // mode ID, desktop, render buffer and refresh identify our write.
            return direct.modeID == display.current?.modeID && direct.id == display.current?.id &&
                unchangedGroup(display, screens)
        }
    }

    @Published private(set) var transaction: Transaction?
    @Published private(set) var seconds = 0
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    private let backend: Backend
    // A display number can be reused before the timeout. A disconnect observed
    // even once ends ownership, including when the original panel returns.
    private var bindings: [ID:String] = [:]
    private var reportsBeforePreview: Set<String>?
    @Published var sceneActive = false {
        didSet { if sceneActive { cancelReconnect() } }
    }
    @Published private(set) var reconnectTitle: String?
    private var reconnect: Task<Void, Never>?
    private var candidate: [Listing]?
    private var topologyRevision = 0
    private var previewEDID: Data?
    private var previewStarted: ContinuousClock.Instant?
    #if arch(x86_64) && XE_GUI && XE_CONTROL && !XE_TEST
    private var wakeCheck: Task<Void, Never>?
    private var beforeSleep: (Listing, Set<String>)?

    // One read after actual system sleep, only for a managed Intel laptop.
    // Absent/filtered kernel diagnostics must never cause a mode change.
    private func wakePanel() -> Listing? {
        guard !blocked, !reconnectPending, !backend.recovering(), !LAN.shared.busy,
              !DisplayLight.shared.adjusting, !DisplayLight.shared.busy else { return nil }
        let screens = backend.screens()
        guard let panel = screens.first, Self.nativeResetMode(panel,in:screens) != nil,
              backend.physical(panel.id), let target = HiDPIOverride.verifiedTarget(panel,in:screens),
              HiDPIOverride.state(target) == .ours else { return nil }
        return panel
    }

    private func checkWakeScaling() {
        wakeCheck?.cancel()
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 15 else { return }
        if sleeping {
            beforeSleep = nil
            if let panel = wakePanel(), let reports = backend.restartReports() {
                beforeSleep = (panel,reports)
                NSLog("XeControl: captured managed Intel panel before sleep")
            }
            return
        }
        defer { beforeSleep = nil }
        guard let (old,reports) = beforeSleep, let pixels = old.current?.pixels else { return }
        let start = ContinuousClock.now
        wakeCheck = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            guard let self, let panel = self.wakePanel(), panel.samePanel(as:old),
                  panel.native == old.native, Transaction.matches(panel.current,old.current),
                  CGDisplayIsAsleep(panel.id) == 0 else { return }
            let revision = self.topologyRevision
            let mismatch = await Task.detached(priority:.utility) {
                let log = runTool("/usr/bin/log", ["show","--last","8s","--style","compact",
                    "--info","--predicate",WakeScan.predicate], requireSuccess:true)
                return WakeScan.mismatch(log,native:old.native,pixels:pixels)
            }.value
            guard mismatch else {
                NSLog("XeControl: no confirmed Intel scan mismatch after wake")
                return
            }
            guard !Task.isCancelled, !self.sleeping, start.duration(to:.now) < .seconds(9),
                  self.topologyRevision == revision, self.backend.restartReports() == reports,
                  self.wakePanel() == panel, CGDisplayIsAsleep(panel.id) == 0,
                  ![CGEventType.leftMouseDown,.rightMouseDown,.keyDown,.scrollWheel].contains(where:{
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0) < 2
                  }) else { return }
            NSLog("XeControl: Intel scan and submitted frame dimensions diverged after wake")
            self.resetScaling(panel,lang:.systemDefault)
        }
    }
    #endif
    func detached(_ id: ID, at event: ContinuousClock.Instant) {
        guard let start = previewStarted, event >= start else { return }
        if let tx = interrupted {
            guard id == tx.baseline.id || id == tx.companion?.id ||
                candidate?.contains(where:{ $0.id == id }) == true else { return }
            if relaunchedMode != nil { abandonReconnect(); return }
            topologyRevision &+= 1
            candidate = nil
            reconnectTitle = nil
        } else if bindings[id] != nil {
            interruptPreview()
        }
    }
    private var previewLanguage = Lang.systemDefault
    private var sleeping = false
    private var interrupted: Transaction?
    private var expires: ContinuousClock.Instant?
    var reconnectPending: Bool { interrupted != nil }
    private func cancelReconnect() {
        if reconnectPending { status = "" }
        reconnect?.cancel()
        reconnect = nil
        candidate = nil
        reconnectTitle = nil
        if relaunchedMode != nil { discardEntry(); relaunchedMode = nil }
        interrupted = nil
        expires = nil
    }

    // A display UUID can follow the port. Require independent hardware evidence
    // on both sides of the disconnect before writing without a user gesture.
    static func strongIdentity(_ display: Listing, edid: Data?) -> Bool {
        if display.isBuiltin { return true }
        guard let edid, let vendor = UInt32(display.vendorHex,radix:16),
              let model = UInt32(display.modelHex,radix:16),
              DisplayResolution.preferredTiming(edid,vendor:vendor,model:model) != nil,
              display.serial > 255, ![1234,12345,123456,1234567,12345678,123456789,1234567890,
                0x01010101,0x01234567,0x12345678,0x87654321,0xffffffff].contains(display.serial)
        else { return false }
        let bytes = edid.dropFirst(12).prefix(4)
        return Set(bytes).count > 1 && bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } == display.serial
    }

    private func interruptPreview() {
        guard let tx = transaction, recovery == nil else { return }
        preparation?.cancel()
        clearPreview()
        guard tx.baseline.role == .independent, tx.baseline.panelUUID != nil,
              tx.independentCount == 1 || tx.companion != nil else {
            status = previewLanguage.t("显示器已断开，请核对显示设置。","Display disconnected. Check Display Settings.")
            return
        }
        awaitReconnect(tx,until:backend.now().advanced(by:.seconds(90)))
    }

    private func awaitReconnect(_ tx: Transaction, until end: ContinuousClock.Instant) {
        interrupted = tx
        expires = end
        status = previewLanguage.t("预览已中断，正在等待显示器重新连接。","Preview interrupted. Waiting for the display to reconnect.")
        reconnect = Task { @MainActor [weak self] in
            var last = [Listing]()
            var stable = 0
            var revision = -1
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
                guard let self, let end = expires else { return }
                guard backend.now() < end else {
                    cancelReconnect()
                    status = previewLanguage.t("恢复已过期，请核对显示设置。","Recovery expired. Check Display Settings.")
                    return
                }
                guard !sleeping else { last = []; stable = 0; continue }
                if revision != topologyRevision { revision = topologyRevision; stable = 0 }
                // Wait on notifications once the topology is settled. Keep only
                // the expiry clock running for an unplugged display.
                if stable >= 8 || candidate != nil { continue }
                let screens = backend.screens().sorted { $0.id < $1.id }
                if changedSincePreview(tx,screens) { abandonReconnect(); return }
                if screens != last { stable = 0; candidate = nil; reconnectTitle = nil }
                last = screens
                stable += 1
                guard stable >= 3, candidate == nil, let (panel,original) = resolve(tx,screens) else { continue }
                candidate = screens
                if relaunchedMode == nil, Self.strongIdentity(panel,edid:previewEDID),
                   screens.filter({ $0.vendorHex == panel.vendorHex && $0.modelHex == panel.modelHex &&
                       $0.serial == panel.serial }).count == 1 {
                    restoreReconnected(previewLanguage)
                } else {
                    status = relaunchedMode != nil
                        ? previewLanguage.t("上次预览意外中断，可恢复原显示模式。","The last preview was interrupted. You can restore the previous mode.")
                        : previewLanguage.t("无法确认是否为原屏幕。若是，请恢复预览前的模式。","If this is the same display, restore its previous mode.")
                    reconnectTitle = previewLanguage.t("恢复至 ","Restore ") + original.sizeLabel + (original.isHiDPI ? " · HiDPI" : "")
                }
            }
        }
    }

    private func abandonReconnect() {
        cancelReconnect()
        status = previewLanguage.t("显示状态已变化，已停止恢复。","Display changed. Recovery stopped.")
    }

    private func changedSincePreview(_ tx: Transaction, _ screens: [Listing]) -> Bool {
        if relaunchedMode != nil {
            return screens.count != 1 || !tx.verified(screens)
        }
        for panel in screens {
            if let mode = panel.current, panel.panelUUID == tx.baseline.panelUUID,
               mode.group != tx.direct.group || mode.milliHz != tx.direct.milliHz { return true }
            if let peer = tx.companion, panel.panelUUID == peer.panelUUID, let mode = panel.current,
               mode.group != peer.current?.group || mode.milliHz != peer.current?.milliHz { return true }
        }
        return false
    }

    private func resolve(_ tx: Transaction, _ screens: [Listing]) -> (Listing,Choice)? {
        let old = tx.baseline
        let previous = relaunchedMode ?? old.current
        guard screens.count == tx.independentCount, identities(screens) != nil,
              screens.allSatisfy({ $0.role == .independent && !$0.mirrored && $0.canReselectCurrent &&
                  DisplayResolution.panelKey($0,in:screens) != nil }),
              let panel = screens.first(where:{ $0.panelUUID == old.panelUUID }),
              panel.vendorHex == old.vendorHex, panel.modelHex == old.modelHex, panel.serial == old.serial,
              panel.isBuiltin == old.isBuiltin, panel.native == old.native,
              panel.current?.group == tx.direct.group, panel.current?.milliHz == tx.direct.milliHz,
              let original = panel.choices.first(where:{ $0.safe && $0.group == previous?.group &&
                  $0.milliHz == previous?.milliHz }), backend.edid(panel.id) == previewEDID else { return nil }
        if let relaunchedMode {
            guard backend.physical(panel.id), Transaction.matches(panel.current,tx.direct),
                  Transaction.matches(original,relaunchedMode) else { return nil }
        }
        if let peer = tx.companion {
            guard screens.contains(where:{ $0.samePanel(as:peer) && Transaction.matches($0.current,peer.current) }),
                  backend.canRestorePair(screens) else { return nil }
        }
        return (panel,original)
    }

    func restoreReconnected(_ lang: Lang) {
        guard let tx = interrupted, let candidate, !sleeping, !blocked, let expires,
              backend.now() < expires else { abandonReconnect(); return }
        guard recoveryAllowed(lang) else {
            let reason = status
            cancelReconnect()
            status = reason
            return
        }
        let screens = backend.screens().sorted { $0.id < $1.id }
        guard screens == candidate, let (panel,original) = resolve(tx,screens) else { abandonReconnect(); return }
        cancelReconnect()
        busy = true
        // The previous display number and mode indexes died with the connection.
        // apply() captures the companion's current mode in this same session write.
        if case .failure(let error) = backend.apply(panel.id,original,false) {
            busy = false
            status = error.localizedDescription
            return
        }
        status = lang.t("正在核对原桌面…","Checking the previous desktop…")
        recovery = Task { @MainActor in
            defer { busy = false; recovery = nil }
            for _ in 0..<12 {
                do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
                let live = backend.screens()
                guard recoveryAllowed(lang) else { return }
                if tx.companionUnchanged(live), live.contains(where:{
                    $0.samePanel(as:panel) && $0.role == .independent && !$0.mirrored && Transaction.matches($0.current,original)
                }) {
                    status = lang.t("已还原至 ","Restored ") + original.sizeLabel
                    return
                }
            }
            status = lang.t("未能确认恢复，请核对显示设置。","Could not confirm recovery. Check Display Settings.")
        }
    }
    private func canChangeMode(_ lang: Lang) -> Bool {
        guard !sleeping else { return false }
        guard !sceneActive else {
            status = lang.t("正在应用场景，完成后再切换显示模式。","Wait for the scene to finish before changing display modes.")
            return false
        }
        if !backend.recovering() { return true }
        status = lang.t("显卡尚未恢复，已暂停切换。请先保存工作并查看本机体检。",
                        "The GPU has not recovered. Display changes are paused. Save your work and check Overview.")
        return false
    }
    private func recoveryAllowed(_ lang: Lang) -> Bool {
        guard canChangeMode(lang) else { return false }
        guard let before = reportsBeforePreview, let after = backend.restartReports(),
              after.isSubset(of:before) else {
            status = lang.t("无法确认显卡稳定，已停止自动切换。请核对系统显示器设置。",
                            "Automatic switching stopped. Check GPU status and Display Settings.")
            return false
        }
        return true
    }
    private var preparation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var recovery: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    var blocked: Bool { sceneActive || busy || transaction != nil }
    func density(on screen: Listing) -> Bool {
        return screen.current?.isHiDPI ?? false
    }

    // Read the desktop from macOS, including changes made while XeControl was
    // closed. Only an unconfirmed preview temporarily retains its baseline.
    func preferredDensity(on screen: Listing) -> Bool {
        if let tx = transaction, tx.baseline.samePanel(as:screen) {
            return tx.baseline.current?.isHiDPI ?? false
        }
        return density(on:screen)
    }
    private func densityTarget(on screen: Listing) -> Choice? {
        guard !busy, seconds == 0, transaction == nil, screen.editable, screen.canReselectCurrent,
              let current = screen.current else { return nil }
        let desired = !density(on: screen)
        let size = current.size
        let modes = screen.selectableModes(includeInset: screen.isBuiltin,includeOtherRatios:true)
            .filter { $0.isHiDPI == desired && $0.size == size }
        return modes.min(by: {
            abs($0.milliHz - current.milliHz) < abs($1.milliHz - current.milliHz)
        })
    }

    func densityAvailable(on screen: Listing) -> Bool {
        densityTarget(on: screen) != nil
    }

    func setDensity(_ enabled: Bool, on screen: Listing, inventory: [Listing], lang: Lang) {
        guard enabled != density(on: screen) else { return }
        guard inventory.contains(screen), backend.screens().contains(screen), let target = densityTarget(on: screen) else {
            status = lang.t("当前尺寸只支持一种清晰度。", "Only one clarity setting is available at this size.")
            return
        }
        select(target, on: screen, inventory: inventory, lang: lang)
    }

    private func identities(_ screens: [Listing]) -> [ID:String]? {
        var result: [ID:String] = [:]
        for screen in screens {
            guard result[screen.id] == nil, let identity = backend.displayIdentity(screen.id),
                  !identity.isEmpty else { return nil }
            if let uuid = UUID(uuidString:identity) {
                guard uuid == screen.panelUUID, DisplayResolution.panelKey(screen,in:screens) != nil else { return nil }
            }
            result[screen.id] = identity
        }
        return result
    }

    private func sameIdentity(_ screens: [Listing]) -> Bool {
        guard !bindings.isEmpty, identities(screens) == bindings else {
            bindings.removeAll()
            return false
        }
        return true
    }

    @objc private func screensChanged(_ notification: Notification) {
        guard !sleeping else { return }
        topologyRevision &+= 1
        if let tx = interrupted {
            if changedSincePreview(tx,backend.screens()) { abandonReconnect() }
            else { candidate = nil; reconnectTitle = nil }
        } else if let tx = transaction, recovery == nil {
            let screens = backend.screens()
            if !sameIdentity(screens) { interruptPreview() }
            else if seconds > 0, let target = screens.first(where:{ $0.samePanel(as:tx.baseline) }),
                    target.current != nil, !Transaction.matches(target.current,tx.direct) {
                clearPreview()
                status = previewLanguage.t("显示模式已更改，预览已结束。","Display mode changed. Preview ended.")
            }
        }
    }

    @objc private func sleepChanged(_ notification: Notification) {
        topologyRevision &+= 1
        sleeping = notification.name == NSWorkspace.willSleepNotification
        #if arch(x86_64) && XE_GUI && XE_CONTROL && !XE_TEST
        checkWakeScaling()
        #endif
        candidate = nil
        reconnectTitle = nil
        if sleeping { interruptPreview() }
    }

    private func verified(_ tx: Transaction, in screens: [Listing]) -> Bool {
        sameIdentity(screens) && tx.verified(screens)
    }

    // On some Intel built-in panels the compositor still reports correct
    // geometry after a bad wake. Without matching driver evidence this stays manual.
    static func nativeResetMode(_ panel: Listing, in screens: [Listing]) -> Choice? {
        guard screens == [panel], panel.isBuiltin, panel.role == .independent,
              !panel.mirrored, panel.panelUUID != nil, panel.reference != .unconfirmed,
              panel.canReselectCurrent, let old = panel.current, old.isHiDPI,
              old.safe, old.milliHz > 0, old.pixels != panel.native else { return nil }
        let native = panel.choices.filter {
            $0.safe && $0.size == panel.native && $0.pixels == panel.native && $0.milliHz == old.milliHz
        }
        return native.count == 1 ? native[0] : nil
    }

    func resetScaling(_ panel: Listing, lang: Lang) {
        let screens = backend.screens()
        guard !blocked, !reconnectPending, let native = Self.nativeResetMode(panel,in:screens) else {
            status = lang.t("屏幕状态已变化，未重设缩放。","Display changed. Scaling was left alone.")
            return
        }
        select(native,on:panel,inventory:screens,lang:lang,resetScaling:true)
    }

    private func verify(_ tx: Transaction, lang: Lang, resetScaling: Bool) {
        previewLanguage = lang
        transaction = tx
        if !backend.requiresStableReadback && !resetScaling {
            busy = false
            startTimer(lang)
            return
        }
        busy = true
        status = lang.t("正在核对实际分辨率…","Checking the active resolution…")
        preparation = Task { @MainActor in
            defer { preparation = nil }
            var stable = 0
            for _ in 0..<18 {
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
                stable = verified(tx, in:backend.screens()) ? stable + 1 : 0
                if stable >= (resetScaling ? 10 : 2) {
                    busy = false
                    if resetScaling { revert(lang) } else { startTimer(lang) }
                    return
                }
            }
            busy = false
            revert(lang, failed:true)
        }
    }

    init(backend: Backend, notifications: NotificationCenter = .default) {
        self.backend = backend
        super.init()
        let workspace = notifications === NotificationCenter.default ? NSWorkspace.shared.notificationCenter : notifications
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self,selector:#selector(sleepChanged(_:)),name:name,object:nil)
        }
        notifications.addObserver(self, selector: #selector(screensChanged(_:)),
                                  name: NSApplication.didChangeScreenParametersNotification, object: nil)
        notifications.addObserver(self, selector: #selector(terminating(_:)),
                                  name: NSApplication.willTerminateNotification, object: nil)
        resumeInterrupted()
    }

    func visibleScreens() -> [Listing] { backend.screens() }

    private func current(_ expected: Listing) -> [Listing]? {
        guard !blocked, expected.editable else { return nil }
        let screens = backend.screens()
        return screens.contains(expected) ? screens : nil
    }

    func select(_ choice: Choice, on screen: Listing, inventory: [Listing], lang: Lang) {
        select(choice,on:screen,inventory:inventory,lang:lang,resetScaling:false)
    }

    private func select(_ choice: Choice, on screen: Listing, inventory: [Listing], lang: Lang, resetScaling: Bool) {
        guard canChangeMode(lang) else { return }
        let t = lang.t
        guard inventory.contains(screen), let screens = current(screen), screens.count == inventory.count,
              screen.selectableModes(includeInset:screen.isBuiltin,includeOtherRatios:true).contains(choice),
              choice.id != screen.current?.id else {
            status = t("显示器状态已变化，请刷新。","Display changed. Please refresh.")
            return
        }
        guard screen.canReselectCurrent else {
            status = t("当前模式不在可还原列表中。请先在系统设置中选择默认模式。",
                       "This mode cannot be reselected. Choose Default in Display Settings first.")
            return
        }
        guard let group = Transaction.followers(of: screen, in: inventory) else {
            status = t("无法核对镜像组的显示器身份。请先在系统设置中停止镜像，再刷新。",
                       "Cannot identify every display in the mirror set. Stop mirroring in Display Settings and refresh.")
            return
        }
        let peer = screens.count == 2 && screen.role == .independent
            ? screens.first { $0.id != screen.id && $0.role == .independent && !$0.mirrored } : nil
        if screen.role == .independent && screens.count == 2 && peer == nil {
            status = t("另一块屏幕未就绪，请刷新后重试。","The other display is not ready. Refresh and try again.")
            return
        }
        if let peer, !inventory.contains(peer) || peer.current == nil ||
            DisplayResolution.panelKey(peer,in:screens) == nil || DisplayResolution.panelKey(screen,in:screens) == nil {
            status = t("另一块屏幕已变化，请刷新后重试。","The other display changed. Refresh and try again.")
            return
        }
        if peer != nil && !backend.canRestorePair(screens) {
            status = t("无法确认双屏能安全还原，暂未切换。","Cannot verify dual-display restoration. No changes made.")
            return
        }
        var tx = Transaction(baseline: screen, requested: choice.size, direct: choice,
                             originalGroup: group, companion:peer,
                             independentCount:screen.role == .independent ? screens.count : nil)
        guard tx.restored(screens) else {
            status = t("显示器状态已变化，请刷新。","Display changed. Please refresh.")
            return
        }
        guard let reports = backend.restartReports(), let identities = identities(screens),
              screens.allSatisfy({ live in inventory.contains { live.samePanel(as:$0) } }) else {
            status = t("无法核对屏幕身份或显卡状态，请刷新。","Cannot verify display identity or GPU status. Refresh and try again.")
            return
        }
        cancelReconnect()
        previewStarted = backend.now()
        previewEDID = backend.edid(screen.id)
        bindings = identities
        reportsBeforePreview = reports
        busy = true
        guard record(tx,reports:reports) else {
            clearPreview()
            status = t("无法独占保存预览记录，未切换显示模式。","Cannot reserve the preview record. Display unchanged.")
            return
        }
        switch backend.apply(screen.id, choice, false) {
        case .failure(let e):
            clearPreview()
            status = e.localizedDescription
        case .success:
            // A peer already reset by the switch may be restored. A later
            // selection of Default in System Settings belongs to the user.
            if let peer, backend.requiresStableReadback,
               let other = backend.screens().first(where:{ $0.samePanel(as:peer) }),
               other.reference != .unconfirmed, other.current?.size == other.standard,
               other.current?.pixels == other.native, !Transaction.matches(other.current,peer.current) {
                tx.initialReset = other.current
            }
            verify(tx,lang:lang,resetScaling:resetScaling)
        }
    }


    private func startTimer(_ lang: Lang) {
        status = ""
        seconds = 15
        timer?.cancel()
        let end = backend.now().advanced(by: .seconds(15))
        deadline = end
        timer = Task { @MainActor in
            while !Task.isCancelled {
                let left = backend.now().duration(to: end)
                if left <= .zero { revert(lang); return }
                seconds = min(15, Int(left.components.seconds) + 1)
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    func keep(_ lang: Lang) {
        guard !busy, let tx = transaction, seconds > 0 else { return }
        guard recoveryAllowed(lang) else { revert(lang, failed: true); return }
        // The main run loop can stall or sleep past the deadline before the next timer tick.
        guard let deadline, backend.now() < deadline, verified(tx,in:backend.screens()) else { revert(lang); return }
        let t = lang.t
        // A crash inside permanent apply must never offer to undo an explicit Keep.
        if let entry, ftruncate(entry.fileDescriptor,0) != 0 { revert(lang); return }
        switch backend.apply(tx.baseline.id, tx.direct, true) {
        case .failure(let error):
            status = error.localizedDescription
            return // keep the original deadline and recovery choice
        case .success:
            guard verified(tx,in:backend.screens()) else { revert(lang); return }
            status = t("已保留此显示模式。","Display mode kept.")
        }
        clearPreview()
    }

    private func clearPreview() {
        discardEntry()
        timer?.cancel()
        bindings.removeAll()
        deadline = nil
        seconds = 0
        transaction = nil
        busy = false
    }

    private func restore(_ tx: inout Transaction, lang: Lang, failed: Bool = false) -> Bool {
        let screens = backend.screens()
        guard recoveryAllowed(lang) else {
            clearPreview()
            return false
        }
        guard sameIdentity(screens) else { interruptPreview(); return false }
        if tx.restored(screens) { return true }
        if let peer = tx.companion, let restorePair = backend.restorePair {
            guard screens.count == 2,
                  let target = screens.first(where:{ $0.samePanel(as:tx.baseline) }),
                  let other = screens.first(where:{ $0.samePanel(as:peer) }),
                  tx.unchangedGroup(target,screens), other.role == .independent, !other.mirrored,
                  other.current != nil else { return true }
            let dropped = (failed || preparation != nil) && Transaction.matches(other.current,tx.initialReset)
            guard Transaction.matches(target.current,tx.direct) ||
                (dropped && Transaction.matches(target.current,tx.baseline.current)) else { return true }
            let preserved = dropped ? peer : other
            // Verify the peer mode we actually preserved, including a later
            // manual selection. Keep the original preview intact for retries.
            tx.companion = preserved
            if case .failure(let error) = restorePair([tx.baseline,preserved]) {
                status = error.localizedDescription
                // A disconnect inside applyPair invalidates this retry.
                return !verified(tx,in:backend.screens())
            }
        } else if let display = screens.first(where: { $0.samePanel(as:tx.baseline) }),
                  tx.unchangedGroup(display,screens), let original = tx.baseline.current,
                  display.current?.id != original.id,
                  tx.verified(screens),
                  case .failure(let error) = backend.apply(tx.baseline.id, original, false) {
            status = error.localizedDescription
            return false
        }
        return true
    }

    func revert(_ lang: Lang, failed: Bool = false) {
        guard !busy, var expected = transaction else { return }
        timer?.cancel()
        deadline = nil
        seconds = 0
        guard restore(&expected,lang:lang,failed:failed) else { return }
        let tx = expected
        busy = true
        let t = lang.t
        status = t("正在核对原桌面…","Checking the previous desktop…")
        recovery = Task { @MainActor in
            defer { recovery = nil }
            for _ in 0..<16 {
                guard !Task.isCancelled else { return }
                let screens = backend.screens()
                if sameIdentity(screens), tx.restored(screens), let original = tx.baseline.current {
                    clearPreview()
                    status = failed ? t("未能确认新模式，已还原至 \(original.sizeLabel)。","Mode verification failed. Restored \(original.sizeLabel).")
                        : t("已还原至 \(original.sizeLabel)。","Restored \(original.sizeLabel).")
                    return
                }
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
            busy = false
            if verified(tx,in:backend.screens()) {
                status = t("仍在使用试用模式，请重试还原。","Preview mode is still active. Retry restoring.")
            } else {
                clearPreview()
                status = t("显示状态已变化，请核对系统显示器设置。","Display state changed. Check Display Settings.")
            }
        }
    }

    func finishPreview(_ lang: Lang) async -> Bool {
        if let preparation {
            preparation.cancel()
            busy = false
        }
        if !busy, transaction != nil { revert(lang) }
        await recovery?.value
        cancelReconnect()
        return transaction == nil
    }

    @objc private func terminating(_ notification: Notification) {
        #if arch(x86_64) && XE_GUI && XE_CONTROL && !XE_TEST
        wakeCheck?.cancel()
        #endif
        preparation?.cancel()
        recovery?.cancel()
        if recovery == nil, var tx = transaction { _ = restore(&tx, lang: .systemDefault) }
        clearPreview()
        cancelReconnect()
    }
}
