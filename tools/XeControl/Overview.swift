import SwiftUI
import IOKit
import Metal
import SystemConfiguration

// Same vector artwork as the interactive design. Rendered by AppKit at the window's scale.
@MainActor enum XeArt {
    static let laptop=NSImage(data:Data(#"""
<svg class="machine laptop" aria-hidden="true" width="600" height="336" viewBox="0 0 300 168" xmlns="http://www.w3.org/2000/svg">
<defs>
<linearGradient id="device2sky" x2="1" y2="1">
<stop offset="0" stop-color="#69c7ff"/>
<stop offset="0.25" stop-color="#c0eeff"/>
<stop offset="0.5" stop-color="#ae9aff"/>
<stop offset="0.75" stop-color="#4078fe"/>
<stop offset="1" stop-color="#3632c4"/>
</linearGradient>
<linearGradient id="device2sea" x2="0" y2="1">
<stop offset="0" stop-color="#c0eeff"/>
<stop offset="0.25" stop-color="#69c7ff"/>
<stop offset="0.5" stop-color="#4078fe"/>
<stop offset="0.75" stop-color="#3632c4"/>
<stop offset="1" stop-color="#0b124e"/>
</linearGradient>
<linearGradient id="device2rib" x2="1" y2="1">
<stop offset="0" stop-color="#4078fe"/>
<stop offset="0.25" stop-color="#3632c4"/>
<stop offset="0.5" stop-color="#0b124e"/>
<stop offset="0.75" stop-color="#4078fe"/>
<stop offset="1" stop-color="#c0eeff"/>
</linearGradient>
<linearGradient id="device2floor" x2="1" y2="1">
<stop offset="0" stop-color="#69c7ff"/>
<stop offset="0.3333333333333333" stop-color="#4078fe"/>
<stop offset="0.6666666666666666" stop-color="#3632c4"/>
<stop offset="1" stop-color="#0b124e"/>
</linearGradient>
<linearGradient id="device2ink" x1="0" y1="1" x2="1" y2="0">
<stop offset="0" stop-color="#0b124e"/>
<stop offset="0.25" stop-color="#3632c4"/>
<stop offset="0.5" stop-color="#4078fe"/>
<stop offset="0.75" stop-color="#69c7ff"/>
<stop offset="1" stop-color="#c0eeff"/>
</linearGradient>
<linearGradient id="device2slv" x2="1" y2="0">
<stop offset="0" stop-color="#565e6b"/>
<stop offset="0.16666666666666666" stop-color="#eef3f9"/>
<stop offset="0.3333333333333333" stop-color="#9b9fac"/>
<stop offset="0.5" stop-color="#e3e6eb"/>
<stop offset="0.6666666666666666" stop-color="#8f96a1"/>
<stop offset="0.8333333333333334" stop-color="#f4f5f7"/>
<stop offset="1" stop-color="#606875"/>
</linearGradient>
<linearGradient id="device2foot" x2="0" y2="1">
<stop offset="0" stop-color="#737989"/>
<stop offset="0.3333333333333333" stop-color="#b6bfcb"/>
<stop offset="0.6666666666666666" stop-color="#f4f6f7"/>
<stop offset="1" stop-color="#989eaf"/>
</linearGradient>
<linearGradient id="device2case" x2="1" y2="0">
<stop offset="0" stop-color="#9daabe"/>
<stop offset="0.25" stop-color="#f7f9fb"/>
<stop offset="0.5" stop-color="#fff"/>
<stop offset="0.75" stop-color="#edeff4"/>
<stop offset="1" stop-color="#acb6c5"/>
</linearGradient>
<linearGradient id="device2bevel" x2="0" y2="1">
<stop offset="0" stop-color="#535d6a"/>
<stop offset="0.5" stop-color="#212730"/>
<stop offset="1" stop-color="#030608"/>
</linearGradient>
<clipPath id="device2mask">
<rect x="27" y="8" width="246" height="149" rx="6" fill="white" stroke="none" stroke-width="1"/>
</clipPath>
</defs>
<rect x="22" y="3" width="256" height="159" rx="10" fill="#0b0d13" stroke="url(#device2slv)" stroke-width="2.4"/>
<g clip-path="url(#device2mask)">
<g transform="translate(27 8) scale(1.025 0.9933333333333333)">
 <path fill="url(#device2sky)" d="M0 0h240v150H0z"/>
 <path fill="url(#device2sea)" d="M-30 54C68 99 80 -25 195 -10L260 -30V180H-30Z"/>
 <path fill="url(#device2rib)" d="M-25 74C72 149 123 -37 260 4V180H-25Z"/>
 <path fill="url(#device2floor)" d="M-25 84C100 160 138 -18 251 27V170H-25Z"/>
 <path fill="url(#device2ink)" d="M-25 86C100 162 156 -5 251 36V180H-25Z"/>
 <path fill="url(#device2sea)" d="M-25 92C91 167 144 41 253 66V162H-25Z"/>
 <path fill="url(#device2rib)" d="M-25 99C79 194 177 40 263 96V164H-25Z"/>
 <path fill="url(#device2floor)" d="M-25 122C72 203 186 50 263 122V174H-25Z"/>
 <path fill="url(#device2ink)" d="M29 151C117 152 157 105 244 121V154H29Z"/>
</g>
</g>
<rect x="136" y="6" width="28" height="8" rx="2.8" fill="#090b10" stroke="none" stroke-width="1"/>
<circle cx="150" cy="10" r="1" fill="#242c45"/>
<path d="M1 159H299v3q-4 6-19 6H20Q5 168 1 162Z" fill="url(#device2slv)"/>
<path d="M1 159H299" stroke="#e0e3eb" stroke-width="1.4"/>
<path d="M129 159h42q-2 4-6 4h-30q-4 0-6-4" fill="#9095a0"/>
<path d="M10 166h280" stroke="#49505d" opacity=".5"/>
</svg>
"""#.utf8))
    static let desktop=NSImage(data:Data(#"""
<svg class="machine desktop" aria-hidden="true" width="600" height="424" viewBox="0 0 300 212" xmlns="http://www.w3.org/2000/svg">
<defs>
<linearGradient id="device1sky" x2="1" y2="1">
<stop offset="0" stop-color="#64e0ff"/>
<stop offset="0.25" stop-color="#b3faff"/>
<stop offset="0.5" stop-color="#856fff"/>
<stop offset="0.75" stop-color="#2274ff"/>
<stop offset="1" stop-color="#183ac2"/>
</linearGradient>
<linearGradient id="device1sea" x2="0" y2="1">
<stop offset="0" stop-color="#b3faff"/>
<stop offset="0.25" stop-color="#64e0ff"/>
<stop offset="0.5" stop-color="#2274ff"/>
<stop offset="0.75" stop-color="#183ac2"/>
<stop offset="1" stop-color="#100e59"/>
</linearGradient>
<linearGradient id="device1rib" x2="1" y2="1">
<stop offset="0" stop-color="#2274ff"/>
<stop offset="0.25" stop-color="#183ac2"/>
<stop offset="0.5" stop-color="#100e59"/>
<stop offset="0.75" stop-color="#2274ff"/>
<stop offset="1" stop-color="#b3faff"/>
</linearGradient>
<linearGradient id="device1floor" x2="1" y2="1">
<stop offset="0" stop-color="#64e0ff"/>
<stop offset="0.3333333333333333" stop-color="#2274ff"/>
<stop offset="0.6666666666666666" stop-color="#183ac2"/>
<stop offset="1" stop-color="#100e59"/>
</linearGradient>
<linearGradient id="device1ink" x1="0" y1="1" x2="1" y2="0">
<stop offset="0" stop-color="#100e59"/>
<stop offset="0.25" stop-color="#183ac2"/>
<stop offset="0.5" stop-color="#2274ff"/>
<stop offset="0.75" stop-color="#64e0ff"/>
<stop offset="1" stop-color="#b3faff"/>
</linearGradient>
<linearGradient id="device1slv" x2="1" y2="0">
<stop offset="0" stop-color="#565e6b"/>
<stop offset="0.16666666666666666" stop-color="#eef3f9"/>
<stop offset="0.3333333333333333" stop-color="#9b9fac"/>
<stop offset="0.5" stop-color="#e3e6eb"/>
<stop offset="0.6666666666666666" stop-color="#8f96a1"/>
<stop offset="0.8333333333333334" stop-color="#f4f5f7"/>
<stop offset="1" stop-color="#606875"/>
</linearGradient>
<linearGradient id="device1foot" x2="0" y2="1">
<stop offset="0" stop-color="#737989"/>
<stop offset="0.3333333333333333" stop-color="#b6bfcb"/>
<stop offset="0.6666666666666666" stop-color="#f4f6f7"/>
<stop offset="1" stop-color="#989eaf"/>
</linearGradient>
<linearGradient id="device1case" x2="1" y2="0">
<stop offset="0" stop-color="#9daabe"/>
<stop offset="0.25" stop-color="#f7f9fb"/>
<stop offset="0.5" stop-color="#fff"/>
<stop offset="0.75" stop-color="#edeff4"/>
<stop offset="1" stop-color="#acb6c5"/>
</linearGradient>
<linearGradient id="device1bevel" x2="0" y2="1">
<stop offset="0" stop-color="#535d6a"/>
<stop offset="0.5" stop-color="#212730"/>
<stop offset="1" stop-color="#030608"/>
</linearGradient>
<clipPath id="device1mask">
<rect x="9" y="9" width="282" height="158" rx="3" fill="white" stroke="none" stroke-width="1"/>
</clipPath>
</defs>
<path d="M120 147H180L182 202 198 207Q201 211 195 211H105Q99 211 102 207L118 202Z" fill="url(#device1foot)"/>
<rect x="2" y="2" width="296" height="172" rx="9" fill="url(#device1bevel)" stroke="url(#device1slv)" stroke-width="2"/>
<g clip-path="url(#device1mask)">
<g transform="translate(9 9) scale(1.175 1.0533333333333332)">
 <path fill="url(#device1sky)" d="M0 0h240v150H0z"/>
 <path fill="url(#device1sea)" d="M-30 54C68 99 80 -25 195 -10L260 -30V180H-30Z"/>
 <path fill="url(#device1rib)" d="M-25 74C72 149 123 -37 260 4V180H-25Z"/>
 <path fill="url(#device1floor)" d="M-25 84C100 160 138 -18 251 27V170H-25Z"/>
 <path fill="url(#device1ink)" d="M-25 86C100 162 156 -5 251 36V180H-25Z"/>
 <path fill="url(#device1sea)" d="M-25 92C91 167 144 41 253 66V162H-25Z"/>
 <path fill="url(#device1rib)" d="M-25 99C79 194 177 40 263 96V164H-25Z"/>
 <path fill="url(#device1floor)" d="M-25 122C72 203 186 50 263 122V174H-25Z"/>
 <path fill="url(#device1ink)" d="M29 151C117 152 157 105 244 121V154H29Z"/>
</g>
</g>
<path d="M104 209h92" stroke="#f5f7ff" stroke-width="2"/>
</svg>
"""#.utf8))
    static let pods=NSImage(data:Data(#"""
<svg class="machine pods" aria-hidden="true" width="600" height="518" viewBox="0 0 220 190" xmlns="http://www.w3.org/2000/svg">
<defs>
<linearGradient id="device3sky" x2="1" y2="1">
<stop offset="0" stop-color="#69c7ff"/>
<stop offset="0.25" stop-color="#c0eeff"/>
<stop offset="0.5" stop-color="#ae9aff"/>
<stop offset="0.75" stop-color="#4078fe"/>
<stop offset="1" stop-color="#3632c4"/>
</linearGradient>
<linearGradient id="device3sea" x2="0" y2="1">
<stop offset="0" stop-color="#c0eeff"/>
<stop offset="0.25" stop-color="#69c7ff"/>
<stop offset="0.5" stop-color="#4078fe"/>
<stop offset="0.75" stop-color="#3632c4"/>
<stop offset="1" stop-color="#0b124e"/>
</linearGradient>
<linearGradient id="device3rib" x2="1" y2="1">
<stop offset="0" stop-color="#4078fe"/>
<stop offset="0.25" stop-color="#3632c4"/>
<stop offset="0.5" stop-color="#0b124e"/>
<stop offset="0.75" stop-color="#4078fe"/>
<stop offset="1" stop-color="#c0eeff"/>
</linearGradient>
<linearGradient id="device3floor" x2="1" y2="1">
<stop offset="0" stop-color="#69c7ff"/>
<stop offset="0.3333333333333333" stop-color="#4078fe"/>
<stop offset="0.6666666666666666" stop-color="#3632c4"/>
<stop offset="1" stop-color="#0b124e"/>
</linearGradient>
<linearGradient id="device3ink" x1="0" y1="1" x2="1" y2="0">
<stop offset="0" stop-color="#0b124e"/>
<stop offset="0.25" stop-color="#3632c4"/>
<stop offset="0.5" stop-color="#4078fe"/>
<stop offset="0.75" stop-color="#69c7ff"/>
<stop offset="1" stop-color="#c0eeff"/>
</linearGradient>
<linearGradient id="device3slv" x2="1" y2="0">
<stop offset="0" stop-color="#565e6b"/>
<stop offset="0.16666666666666666" stop-color="#eef3f9"/>
<stop offset="0.3333333333333333" stop-color="#9b9fac"/>
<stop offset="0.5" stop-color="#e3e6eb"/>
<stop offset="0.6666666666666666" stop-color="#8f96a1"/>
<stop offset="0.8333333333333334" stop-color="#f4f5f7"/>
<stop offset="1" stop-color="#606875"/>
</linearGradient>
<linearGradient id="device3foot" x2="0" y2="1">
<stop offset="0" stop-color="#737989"/>
<stop offset="0.3333333333333333" stop-color="#b6bfcb"/>
<stop offset="0.6666666666666666" stop-color="#f4f6f7"/>
<stop offset="1" stop-color="#989eaf"/>
</linearGradient>
<linearGradient id="device3case" x2="1" y2="0">
<stop offset="0" stop-color="#9daabe"/>
<stop offset="0.25" stop-color="#f7f9fb"/>
<stop offset="0.5" stop-color="#fff"/>
<stop offset="0.75" stop-color="#edeff4"/>
<stop offset="1" stop-color="#acb6c5"/>
</linearGradient>
<linearGradient id="device3bevel" x2="0" y2="1">
<stop offset="0" stop-color="#535d6a"/>
<stop offset="0.5" stop-color="#212730"/>
<stop offset="1" stop-color="#030608"/>
</linearGradient>
</defs>
<ellipse cx="110" cy="97" rx="98" ry="21" fill="#c0c9d6" stroke="#e3e9ef" stroke-width="5"/>
<g transform="rotate(-14 59 63)">
<rect x="30" y="38" width="26" height="82" rx="13" fill="url(#device3case)" stroke="#bcc4d0" stroke-width="1"/>
<ellipse cx="59" cy="42" rx="43" ry="34" fill="url(#device3case)" stroke="#bcc4d0" stroke-width="1.3"/>
<ellipse cx="85" cy="51" rx="18" ry="19" fill="url(#device3foot)"/>
<ellipse cx="91" cy="51" rx="13" ry="17" fill="#f3f4f8"/>
<ellipse cx="94" cy="52" rx="6.5" ry="11.5" fill="#252b37"/>
<rect x="26" y="28" width="14" height="22" rx="8" fill="#192334" stroke="none" stroke-width="1"/>
<rect x="35" y="74" width="6" height="15" rx="3" fill="#8c9aa8" stroke="none" stroke-width="1"/>
</g>
<g transform="translate(220 0) scale(-1 1)">
<g transform="rotate(-14 59 63)">
<rect x="30" y="38" width="26" height="82" rx="13" fill="url(#device3case)" stroke="#bcc4d0" stroke-width="1"/>
<ellipse cx="59" cy="42" rx="43" ry="34" fill="url(#device3case)" stroke="#bcc4d0" stroke-width="1.3"/>
<ellipse cx="85" cy="51" rx="18" ry="19" fill="url(#device3foot)"/>
<ellipse cx="91" cy="51" rx="13" ry="17" fill="#f3f4f8"/>
<ellipse cx="94" cy="52" rx="6.5" ry="11.5" fill="#252b37"/>
<rect x="26" y="28" width="14" height="22" rx="8" fill="#192334" stroke="none" stroke-width="1"/>
<rect x="35" y="74" width="6" height="15" rx="3" fill="#8c9aa8" stroke="none" stroke-width="1"/>
</g>
</g>
<path d="M10 97Q110 115 210 97V134Q205 186 151 186H69Q14 186 10 134Z" fill="url(#device3case)" stroke="#b3bdcc" stroke-width="1.5"/>
<path d="M13 100Q110 118 207 100" stroke="white" stroke-width="4" fill="none"/>
<circle cx="110" cy="132" r="3.4" fill="#44bd7e"/>
</svg>
"""#.utf8))
}

struct MacPortrait: View {
    let notebook: Bool
    var width:CGFloat=146
    var body:some View {
        Group {
            if let image=notebook ? XeArt.laptop : XeArt.desktop {
                Image(nsImage:image).resizable().scaledToFit()
            } else { Image(systemName:notebook ? "laptopcomputer" : "desktopcomputer").resizable().scaledToFit() }
        }.frame(width:width).shadow(color:.black.opacity(0.14),radius:3,y:4).accessibilityHidden(true)
    }
}

@MainActor enum MachineInfo {
    static var notebook:Bool { sys("hw.model").contains("Book") || NSScreen.screens.contains { screen in
        guard let n=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(n.uint32Value) != 0
    } }
    static var model:String {
        let id=sys("hw.model")
        for kind in ["MacBookPro","MacBookAir","Macmini","MacStudio","iMac","MacPro","MacBook"] where id.hasPrefix(kind) {
            return ["MacBookPro":"MacBook Pro","MacBookAir":"MacBook Air","Macmini":"Mac mini","MacStudio":"Mac Studio","MacPro":"Mac Pro"][kind] ?? kind
        }
        return notebook ? "MacBook" : "Mac"
    }
    static func screenName(_ raw:String?,builtin:Bool,lang:Lang)->String {
        if builtin {
            if ["MacBookPro18,1","MacBookPro18,2","MacBookPro18,3","MacBookPro18,4"].contains(sys("hw.model")) {
                return lang.t("内建 Liquid Retina XDR","Built-in Liquid Retina XDR")
            }
            if raw=="Built-in Retina Display" { return lang.t("内建视网膜显示屏","Built-in Retina Display") }
            return raw ?? lang.t("内建显示器","Built-in Display")
        }
        return raw ?? lang.t("外接显示器","External Display")
    }
    static func battery()->Int? {
        let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func get(_ key:String)->Double? {
            (IORegistryEntryCreateCFProperty(service,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber)?.doubleValue
        }
        guard let current=get("CurrentCapacity"),let max=get("MaxCapacity"),max>0,current>=0,current<=max else { return nil }
        return Int((100*current/max).rounded())
    }
}

func intelCPUName(_ brand: String) -> String {
    brand.replacingOccurrences(of: "(R)", with: "")
        .replacingOccurrences(of: "(TM)", with: "")
        .replacingOccurrences(of: #"^\d+(?:st|nd|rd|th) Gen (?=Intel )"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\s+CPU\s+@\s+.*$"#, with: "", options: .regularExpression)
}

private struct HardwareDetails: View {
    let lang: Lang
    let refreshed: Date
    @ObservedObject var center: ControlCenter
    @State private var readings: Readings?

    private struct Readings: Sendable {
        let graphics: [String]
        let network: [String]
        let volume: BootVolume?
        let screens: [ScreenMode]?

        static func capture() -> Self {
            let graphics = MTLCopyAllDevices().map { device in
                let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? "—" : name
            }
            let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
            let types = interfaces.compactMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            let network = [kSCNetworkInterfaceTypeIEEE80211 as String, kSCNetworkInterfaceTypeEthernet as String]
                .filter { types.contains($0) }
            let panels = DisplayResolution.online()
            return Self(graphics: graphics, network: network, volume: BootVolume.read(), screens: panels.map(ScreenMode.summary))
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(_ data: Readings) -> some View {
        let t = lang.t
        let connections = data.network.map {
            $0 == kSCNetworkInterfaceTypeIEEE80211 as String ? "Wi-Fi" : t("以太网", "Ethernet")
        }
        let media = data.volume?.ssd.map { $0 ? t("固态盘", "SSD") : t("非固态盘", "Non-SSD") }
        let storage = [data.volume?.bus, media].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 9) {
            if data.graphics.isEmpty {
                row(t("Metal 图形设备", "Metal devices"), "—")
            } else {
                ForEach(data.graphics.indices, id: \.self) { index in
                    let label = t("Metal 图形设备", "Metal device")
                    row(data.graphics.count == 1 ? label : "\(label) \(index + 1)", data.graphics[index])
                }
            }
            Divider()
            row(t("网络接口", "Network interfaces"), connections.isEmpty ? "—" : connections.joined(separator: " · "))
            row(t("启动盘接口与介质", "Startup disk type"), storage.isEmpty ? "—" : storage)
            if let screens = data.screens, !screens.isEmpty {
                Divider()
                ForEach(screens.indices, id: \.self) { index in
                    let screen = screens[index]
                    let title = screen.main ? t("主显示器", "Main display") : t("显示器 \(index + 1)", "Display \(index + 1)")
                    let rate = screen.hertz.map { $0.formatted(.number.precision(.fractionLength(0...2))) + " Hz" } ?? "—"
                    row(title, screen.mirrored ? rate + t(" · 镜像", " · Mirrored") : rate)
                }
            } else {
                row(t("显示器刷新率", "Display refresh rate"), "—")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let readings {
                summary(readings)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .font(.system(size: 13))
        .task(id: refreshed) {
            let next = await Task.detached(priority: .utility) { Readings.capture() }.value
            if !Task.isCancelled { readings = next }
        }
    }

}

struct OverviewTab:View {
    let lang:Lang
    @ObservedObject var center:ControlCenter
    @Binding var introduced:Bool
    var engineeringMode:Bool = XeMode.defaultEngineering
    @State private var showDetails=false
    @State private var completedCheck: Date?
    @XePalette private var scheme: ColorScheme

    private func spec(_ icon:String,_ value:String,_ detail:String) -> some View {
        HStack(alignment:.top,spacing:10) {
            Image(systemName:icon).font(.system(size:15,weight:.medium))
                .frame(width:26,height:26).foregroundStyle(XeUI.accentInk(scheme))
                .background(XeUI.brand.opacity(0.08),in:RoundedRectangle(cornerRadius:7))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:5) {
                Text(value).font(.system(size:14,weight:.semibold))
                    .fixedSize(horizontal:false,vertical:true)
                Text(detail).font(.system(size:12)).foregroundStyle(.secondary)
            }.help(value+" · "+detail)
        }.frame(maxWidth:.infinity,minHeight:42,alignment:.topLeading)
            .accessibilityElement(children:.combine)
    }

    private var checkButton: some View {
        let t = lang.t
        return Button {
            completedCheck = nil
            center.refresh(lang,remember:true)
        } label: {
            HStack(spacing:6) {
                if center.checking {
                    ProgressView().controlSize(.small).scaleEffect(0.8).frame(width:16,height:16)
                        .colorScheme(.dark)
                    Text(t("检查中","Checking"))
                } else if completedCheck != nil {
                    Image(systemName:"checkmark")
                    Text(t("再次体检","Check again"))
                } else {
                    Image(systemName:"heart").overlay {
                        Image(systemName:"waveform.path.ecg").font(.system(size:8))
                    }
                    Text(t("一键体检","Run checkup"))
                }
            }.frame(minWidth:75)
        }
        .buttonStyle(XePrimary()).disabled(center.checking)
        .accessibilityLabel(completedCheck == nil ? t("一键体检","Run checkup") : t("再次体检","Check again"))
        .accessibilityValue(center.checking ? t("检查中","Checking") : completedCheck != nil ? t("已完成","Complete") : "")
        .accessibilityHint(t("检查系统和设备，用内置场景验证图形读回并保存结果。","Checks the system and devices, verifies graphics readback with a built-in scene and saves the result."))
        .help(t("检查系统、设备、日志和图形读回  ⌘D","Check system, devices, logs and graphics readback  ⌘D"))
        .onChange(of:center.timeline.first?.date) { _, date in
            completedCheck = date
        }
        .task(id:completedCheck) {
            guard completedCheck != nil else { return }
            try? await Task.sleep(for:.seconds(2))
            if !Task.isCancelled { completedCheck = nil }
        }
    }
    private func hardware(_ s:SiliconSnapshot) -> some View {
        let t=lang.t
        let nb=MachineInfo.notebook
        let cpu: (name: String, detail: String)
        if XeHost.current.isIntel {
            // On hybrid Intel hosts hw.physicalcpu can count both SMT siblings.
            let threads = Int(sys("hw.logicalcpu")).flatMap { $0 > 0 ? $0 : nil }
            cpu = (intelCPUName(s.cpu), threads.map { t("\($0) 逻辑线程", "\($0) logical threads") } ?? "—")
        } else {
            let cores = sys("hw.physicalcpu") + t(" 核 CPU", " CPU cores")
            let detail: String
            if let p = Int(sys("hw.perflevel0.physicalcpu")), let e = Int(sys("hw.perflevel1.physicalcpu")) {
                detail = "\(p)P + \(e)E"
            } else {
                detail = sys("hw.logicalcpu") + " " + t("线程", "threads")
            }
            cpu = (s.cpu, cores + " · " + detail)
        }
        let metal=s.metal4 ? "Metal 4" : s.metal3 == true ? "Metal 3" : "Metal"
        let gpu=s.gpuCores.map { t("\($0) 核 GPU","\($0)-core GPU") } ?? s.gpu
        let data=try? URL(fileURLWithPath:"/").resourceValues(forKeys:[.volumeTotalCapacityKey,.volumeAvailableCapacityForImportantUsageKey])
        let current=NSScreen.main
        let key=NSDeviceDescriptionKey("NSScreenNumber")
        let id=(current?.deviceDescription[key] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let panel=id
        let display=NSScreen.screens.first { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == panel }
        let mode=CGDisplayCopyDisplayMode(panel)
        let builtin=CGDisplayIsBuiltin(panel) != 0
        let model=sys("hw.model")
        let generation=["MacBookPro18,1":"16","MacBookPro18,2":"16","MacBookPro18,3":"14","MacBookPro18,4":"14"][model]
        let machine=generation.map { $0+t(" 英寸 · 2021","-inch · 2021") } ?? model
        let disk=data?.volumeTotalCapacity.map { ByteCountFormatter.string(fromByteCount:Int64($0),countStyle:.decimal) } ?? "—"
        let free=data?.volumeAvailableCapacityForImportantUsage.map { ByteCountFormatter.string(fromByteCount:$0,countStyle:.decimal) } ?? "—"
        return VStack(alignment:.leading,spacing:14) {
            HStack(spacing:20) {
                MacPortrait(notebook:nb,width:nb ? 153 : 124)
                VStack(alignment:.leading,spacing:8) {
                    Text(XeHost.current.isIntel ? Host.current().localizedName ?? "Intel Mac" : MachineInfo.model)
                        .font(.system(size:22,weight:.semibold)).tracking(-0.45).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    Text(machine+" · macOS "+s.version).font(.system(size:13)).help(model).foregroundStyle(.secondary)
                    if let report = center.report {
                        let count = report.results.filter(\.needsReview).count
                        Label(count > 0 ? t("\(count) 项需留意","\(count) to review") : t("暂无待处理项","Nothing to review"),
                              systemImage:count > 0 ? "exclamationmark.circle" : "checkmark.circle")
                            .font(.callout.weight(.medium)).foregroundStyle(.primary)
                            .padding(.horizontal,8).padding(.vertical,3)
                            .background((count > 0 ? Color.orange : Color.green).opacity(0.13),in:Capsule())
                    }
                }
                Spacer(minLength:0)
                VStack(spacing:9) {
                    checkButton
                    Button(t("深度工程测试","Engineering tests")) { center.openHardwareChecks() }
                        .font(.callout.weight(.medium)).buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityHint(t("打开测试列表，手动选择要运行的测试。","Opens the list of tests to run manually."))
                        .help(t("按需选择读写、显示或媒体测试，打开后不会自动运行。","Choose a test. Opening the panel runs no workloads."))
                }.fixedSize()
            }.frame(minHeight:92)
            Divider()
            HStack(spacing:14) {
                spec("cpu",cpu.name,cpu.detail)
                Divider()
                spec("square.3.layers.3d",gpu,metal+(s.gpu.contains("UHD") && s.gpu.contains("770") ? t(" · 规格 32 EU"," · 32 EU spec") : s.gpuCores != nil ? t(" · 集成图形"," · Integrated") : ""))
                Divider()
                spec("memorychip","\(s.ram) GB",XeHost.current.isIntel ? t("系统内存","System memory") : t("统一内存","Unified memory"))
            }.fixedSize(horizontal:false,vertical:true)
            HStack(spacing:14) {
                spec("internaldrive",disk+" "+t("启动盘","startup"),t("可用 ","Available ")+free)
                Divider()
                spec("display",MachineInfo.screenName(display?.localizedName,builtin:builtin,lang:lang),mode.map { "\($0.pixelWidth) × \($0.pixelHeight)" } ?? "—")
                Divider()
                if let n=MachineInfo.battery() {
                    spec("battery.100",t("电池 ","Battery ")+"\(n)%",ProcessInfo.processInfo.isLowPowerModeEnabled ? t("低电量模式","Low Power Mode") : t("标准模式","Standard"))
                } else {
                    spec("bolt",t("电源管理","Power"),s.limit.map { "PL1 · \($0) W" } ?? "macOS")
                }
            }.fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Button { showDetails.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(t("硬件详情", "Hardware details"))
                        Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }.frame(minHeight:26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(XeUI.brand)
                .accessibilityValue(showDetails ? t("已展开", "Expanded") : t("已收起", "Collapsed"))
                Spacer()
                if XeHost.current == .translated {
                    Text("Rosetta").foregroundStyle(.secondary)
                }
            }.font(.system(size:12))
            if showDetails {
                HardwareDetails(lang: lang, refreshed: s.date, center: center)
            }
        }
        .tint(XeUI.brand)
        .xeCardSurface(hero:true)
    }
    var body:some View {
        XePage {
            if let snapshot=center.snapshot {
                XePair(leading:650,trailing:460) {
                    hardware(snapshot)
                    DiagnosticsPage(lang:lang,center:center,engineeringMode:engineeringMode)
                        .tint(XeUI.brand)
                }
                FirstUseHint(lang:lang,introduced:$introduced)
            } else { ProgressView().frame(maxWidth:.infinity).padding(60) }
        }
    }
}
