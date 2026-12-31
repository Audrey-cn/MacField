import Foundation
import Darwin
import CryptoKit
import CoreGraphics

func runCCS(_ arguments: [String]) throws {
    let verbose = arguments.first == "--verbose"
    let command = Array(arguments.dropFirst(verbose ? 1 : 0))
    guard let executable = command.first, !executable.isEmpty else {
        throw NSError(domain: "Usage: xecontrol ccs-run [--verbose] <cmd> [args...]", code: 2)
    }
    guard XeHost.current.isIntel else {
        throw NSError(domain: "XeControl.CCS", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "ccs-run requires an Intel Mac. Current host: \(XeHost.current.label)."
        ])
    }
    let directory = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()
    let library = directory.appendingPathComponent("libXeCCSUnlock.dylib").path
    let pairing = CCSComponents.current()
    guard pairing.executable != nil else {
        let reason = pairing.reason(.systemDefault) + " " + CCSComponents.setup(.systemDefault)
        throw NSError(domain:"XeControl.CCS",code:1,userInfo:[NSLocalizedDescriptionKey:reason])
    }
    let existing = ProcessInfo.processInfo.environment["DYLD_INSERT_LIBRARIES"]
    let libraries = [library, existing].compactMap { $0 }.filter { !$0.isEmpty }
    if verbose { setenv("XE_CCS_UNLOCK_VERBOSE", "1", 1) }
    setenv("DYLD_INSERT_LIBRARIES", libraries.joined(separator: ":"), 1)
    var argv = command.map { strdup($0) }
    argv.append(nil)
    execvp(executable, &argv)
    let failure = errno
    fputs("xecontrol: \(executable): \(String(cString: strerror(failure)))\n", stderr)
    exit(failure == ENOENT ? 127 : 126)
}


// Match DisplayLight.Route.read byte for byte. Never print a device path,
// transient registry ID or panel serial, including in error messages.
private struct BrightnessPort: Equatable, Sendable {
    let frame: UInt64
    let key: String

    static func read(_ endpoint: UInt64) -> Self? {
        var path = [CChar](repeating:0,count:4096)
        let capacity = UInt32(path.count)
        let frame = xeDDCFramebuffer(endpoint,&path,capacity)
        guard frame != 0, path[0] != 0 else { return nil }
        let digest = SHA256.hash(data:Data(path.prefix { $0 != 0 }.map { UInt8(bitPattern:$0) }))
        return Self(frame:frame,key:digest.map { String(format:"%02x",$0) }.joined())
    }

    static func valid(_ token:String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func unique(_ token:String, in ports:[Self?]) -> Int? {
        guard valid(token), !ports.contains(nil) else { return nil }
        let matches = ports.indices.filter { ports[$0]?.key == token }
        return matches.count == 1 ? matches[0] : nil
    }
}

private struct BrightnessConnection: Equatable, Sendable {
    let id, source, vendor, model, serial: UInt32
    let frame: UInt64
    let mirrored: Bool

    static func current() -> [Self]? {
        guard let outputs = DisplayResolution.online() else { return nil }
        return outputs.map {
            Self(id:$0.id,source:$0.source,vendor:CGDisplayVendorNumber($0.id),
                 model:CGDisplayModelNumber($0.id),serial:CGDisplaySerialNumber($0.id),
                 frame:xeDisplayFramebuffer($0.id),mirrored:$0.mirrored)
        }.sorted { $0.id < $1.id }
    }
}

private func brightnessCLI(_ arguments:[String]) throws {
    func failure(_ message:String) -> NSError {
        NSError(domain:"XeControl.Brightness",code:2,userInfo:[NSLocalizedDescriptionKey:message])
    }
    let trace = arguments == ["--trace"]
    let list = arguments == ["--ports"]
    let reading = arguments.isEmpty || trace || list
    let target = arguments.first.flatMap(Int.init)
    let selector = arguments.count == 3 ? arguments[1] : ""
    if !reading {
        guard let target, (0...100).contains(target),
              arguments.count == 1 || (arguments.count == 3 && ["--display","--port"].contains(selector))
        else { throw failure("Usage: xecontrol brightness [--ports | --trace | 0-100 [--port TOKEN | --display N]]") }
        if selector == "--port", !BrightnessPort.valid(arguments[2]) {
            throw failure("Invalid port token. Copy the full lowercase token from brightness --ports.")
        }
        if selector == "--display" {
            guard let index = Int(arguments[2]), index > 0 else { throw failure("Invalid DDC scan index.") }
            fputs("Warning: --display N selects a responding DDC port by scan order, not a screen. Order can change. Prefer --port TOKEN.\n",stderr)
        }
    }
    let before = reading ? nil : BrightnessConnection.current()
    let probe = Brightness.probe(trace:trace)
    let monitors = probe.levels
    let ports = monitors.map { BrightnessPort.read($0.id) }
    if reading {
        if let fault = probe.fault { print(fault.message(.en)) }
        for (i,p) in monitors.enumerated() {
            let token = ports[i].flatMap { BrightnessPort.unique($0.key,in:ports) == i ? $0.key : nil }
            let identity = token.map { "--port " + $0 } ?? "port unavailable or ambiguous"
            if list { print("DDC/CI scan \(i+1) · \(p.levelLabel) · \(identity)") }
            else {
                // Preserve the exact stdout format consumed by onsite_receipt.py.
                print("DDC/CI \(i+1) · \(p.levelLabel)")
                if !trace { fputs("DDC/CI scan \(i+1) · \(identity)\n",stderr) }
            }
        }
        return
    }
    if let fault = probe.fault { throw failure(fault.message(.en)) }
    let index: Int?
    switch selector {
    case "--port": index = BrightnessPort.unique(arguments[2],in:ports)
    case "--display": index = Int(arguments[2]).map { $0-1 }
    default: index = monitors.count == 1 ? 0 : nil
    }
    guard let target, let i = index, ports.indices.contains(i), let port = ports[i],
          BrightnessPort.unique(port.key,in:ports) == i, let before else {
        throw failure("No unique DDC port. Run brightness --ports and select --port TOKEN.")
    }
    let pending = Brightness.PendingTransfer {
        BrightnessConnection.current() == before && monitors.map { BrightnessPort.read($0.id) } == ports
    }
    guard pending.wanted() else { throw failure("Display connection changed. Rescan before writing.") }
    let outcome = monitors[i].apply(target,pending:pending)
    guard case .verified(let actual) = outcome else { throw failure(outcome.message(.systemDefault)) }
    guard pending.wanted() else { throw failure("Display connection changed during verification. Check the monitor.") }
    print("DDC/CI \(i+1) · verified \(actual.levelLabel)")
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch args.first {
    case "topology" where args.count == 1:
        if XeHost.current.isIntel {
            print(String(cString: xeTopology()))
            print(hfiStatus())
        } else {
            print(XeHost.current.label)
            print(processorStatus())
        }
    case "ccs-run":
        try runCCS(Array(args.dropFirst()))
    case "status" where args.count == 1:
        print(status())
    case "power" where args.count == 1:
        guard XeHost.current.isIntel else {
            print(currentPowerProfile())
            break
        }
        if let pl1 = kernelPowerLimitW() {
            print("Hardware PL1: \(pl1)W (debug.xe_power_limit_w; WhateverXe MSR 0x610)")
        }
        if let live = measurePackagePowerW() {
            print(String(format: "Live RAPL Package Power: %.1f W (MSR 0x611)", live))
        }
        print(String(cString: xeSMCSensors()))
        print(hfiStatus())
    case "power-profile" where args.count == 1 || args.count == 2:
        if args.count == 1 {
            print(currentPowerProfile())
        } else {
            guard let profile = PowerProfile(rawValue: args[1]) else {
                throw NSError(domain: "Power profile must be quiet, balanced, or turbo", code: 2)
            }
            print(try applyPowerProfile(profile))
        }
    case "hidpi" where args.count == 1 || args.count == 2:
        switch args.count == 2 ? args[1] : "status" {
        case "status": print(HiDPIOverride.report())
        case "enable": print(try HiDPIOverride.apply(enable: true))
        case "disable": print(try HiDPIOverride.apply(enable: false))
        default: throw NSError(domain: "Usage: xecontrol hidpi [status|enable|disable]", code: 2)
        }
    case "resolution" where args.count == 1 || args.count == 2 || (args.count == 4 && args[2] == "--display"):
        if args.count == 1 || args[1] == "list" {
            print(DisplayResolution.cliReport())
        } else {
            let idx = args.count == 4 ? (Int(args[3]) ?? 0) : 1
            print(try DisplayResolution.cliSet(args[1], displayIndex: idx))
        }
    case "brightness":
        try brightnessCLI(Array(args.dropFirst()))
    case "continuity" where args.count == 1:
        print(continuityReport())
    case "capabilities" where args.count == 1 || args == ["capabilities", "--json"]:
        let features = CapabilityFacts.capture().items(Lang.systemDefault)
        if args.count == 2 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(features), as: UTF8.self))
        } else {
            for feature in features {
                print("[\(feature.state.label(.systemDefault))] \(feature.title) · \(feature.evidence)\n  \(feature.instructions)")
            }
        }
    case "peripherals" where args == ["peripherals","--json"]:
        print(try deviceJSON(PeripheralSnapshot.capture()))
    case "devices" where args == ["devices", "--json"]:
        print(try deviceJSON(DeviceCheck.capture()))
    case "verify-storage" where args == ["verify-storage", "--temporary-file"]:
        print(try deviceJSON(StorageReadback.run()))
    case "gpu-history" where args == ["gpu-history","--json"]:
        let observation = GPUHistory.Observation(GPUHistory.read(),fallback:{ GPUHistory.hasHold() })
        print(try deviceJSON(observation))
        if observation.status == "unavailable" { exit(1) }
    case "checkup" where args.count == 1 || args == ["checkup","--json"]:
        let report = Checkup.capture(Lang.systemDefault).1
        if args.count == 2 {
            let fields = Checkup.reportFields(host:.current, language:report.language, report:report)
            print(String(decoding:try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys]),as:UTF8.self))
        } else { print(report.summary) }
    case "doctor" where args.count == 1:
        print(doctorReport())
    case "media-observe" where args == ["media-observe","--json"]:
        print(try deviceJSON(VideoObservation.measure()))
    case "media" where args.count == 1 || args == ["media", "--json"]:
        guard XeHost.current.isIntel else {
            if args.count == 2 {
                print(try deviceJSON(["status":"not-applicable", "platform":XeHost.current.label]))
            } else {
                print(XeHost.current.label)
                print(mediaExtensionStatus())
            }
            break
        }
        var audit = MediaAudit.capture()
        let history = GPUHistory.read()
        audit.protection = .init(hold: history?.hold ?? GPUHistory.hasHold(), resets24h: history?.day)
        if args.count == 2 {
            print(audit.json())
        } else {
            print(audit.report())
            print(mediaExtensionStatus())
        }
    case "vram-sample" where args.count == 1 || (args.count == 3 && args[1] == "--count"):
        guard let count = Int(args.count == 1 ? "1" : args[2]), (1...3600).contains(count) else {
            print("Expected --count 1…3600")
            exit(2)
        }
        for i in 0..<count {
            if i > 0 { Thread.sleep(forTimeInterval: 1) }
            let line = try GraphicsMemory.jsonLines([.read()]) + "\n"
            try FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
        }
    case "vram-status" where args == ["vram-status","--json"]:
        let r=BudgetReading.capture()
        let encoder=JSONEncoder()
        var result=try JSONSerialization.jsonObject(with:encoder.encode(r)) as! [String:Any]
        result["matches"]=r.matches
        result["target"]=r.target
        result["host"]=XeHost.current.label
        print(String(decoding:try JSONSerialization.data(withJSONObject:result,options:.sortedKeys),as:UTF8.self))
    case "vram-copy" where args.count==5 && args[2]=="--ram":
        guard let ram=Int(args[3]), args[4]=="auto" || Int(args[4]) != nil else { throw BudgetPlan.Failure.range }
        print(try BudgetPlan.export(URL(fileURLWithPath:args[1]),ram:ram,mb:Int(args[4])).path)
    case "vram-plan" where args.count == 3 && args[1] == "--ram":
        guard let gb = Int(args[2]), (16...192).contains(gb) else {
            throw NSError(domain: "RAM must be 16–192 GB", code: 2)
        }
        print(plan(gb))
    case "audit" where args.count == 2 || (args.count == 3 && args[2] == "--apply-safe"):
        print(try audit(URL(fileURLWithPath: args[1]), apply: args.count == 3))
    default:
        print("XeControl \(XeRelease.version) · \(XeHost.current.label)")
        print("xecontrol power-profile [quiet|balanced|turbo]")
        print("xecontrol status | topology | power | brightness [--ports | --trace | 0-100 [--port TOKEN | --display N]] | resolution [list | <WxH>[@Hz] [--display N]] | continuity")
        print("brightness --display N uses a transient DDC scan index. Use brightness --ports for stable tokens.")
        print("xecontrol capabilities [--json] | checkup [--json] | gpu-history --json | doctor")
        print("xecontrol devices --json | peripherals --json | verify-storage --temporary-file")
        print("xecontrol hidpi [status|enable|disable]")
        print("xecontrol vram-sample [--count 1…3600]")
        print("xecontrol vram-status --json | vram-copy <config.plist> --ram <GiB> <auto|MiB>")
        print("xecontrol vram-plan --ram <GB> | audit <config.plist> [--apply-safe]")
        if XeHost.current.isIntel {
            print("xecontrol media [--json] | media-observe --json | ccs-run [--verbose] <cmd> [args...]")
        }
        exit(args == ["--help"] ? 0 : 2)
    }
} catch {
    fputs("xecontrol: \(error.localizedDescription)\n", stderr)
    exit(1)
}
