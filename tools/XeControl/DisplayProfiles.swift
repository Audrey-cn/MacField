import Foundation
import CoreGraphics
import ColorSync

enum DisplayProfiles {
    struct State: Equatable, Sendable {
        let uuid, profileID: String
        let factory, custom: URL?
        var current: URL? { custom ?? factory }

        func replacing(_ url: URL?) -> Self {
            Self(uuid: uuid, profileID: profileID, factory: factory, custom: url)
        }

        func request(_ url: URL?) -> CFDictionary {
            // A URL equal to the factory URL is still an explicit override.
            [profileID: url as AnyObject? ?? NSNull(),
             "ProfileHostScope": kCFPreferencesCurrentHost,
             "ProfileUserScope": kCFPreferencesCurrentUser] as CFDictionary
        }
    }

    struct Option: Sendable {
        let name: String
        let url: URL
    }

    enum Failure: Error { case changed, invalidProfile, unsupportedScope, rejected, unverified }

    static func decode(_ info: [String: Any], uuid: CFUUID) -> State? {
        guard let device = info["DeviceID"], CFEqual(device as CFTypeRef, uuid),
              info["DeviceClass"] as? String == "mntr",
              let profiles = info["FactoryProfiles"] as? [String: Any] else { return nil }
        let keys = profiles.keys.filter { $0 != "DeviceDefaultProfileID" }
        let defaultID = profiles["DeviceDefaultProfileID"] as? String ??
            (profiles["DeviceDefaultProfileID"] == nil && keys.count == 1 ? keys.first : nil)
        guard let key = defaultID, !key.isEmpty,
              let entry = profiles[key] as? [String: Any],
              let factory = entry["DeviceProfileURL"] as? URL, factory.isFileURL,
              let overrides = (info["CustomProfiles"] ?? [String: Any]()) as? [String: Any] else { return nil }
        let custom = overrides[key] as? URL
        if let value = overrides[key], !(value is NSNull), custom?.isFileURL != true { return nil }
        return State(uuid: CFUUIDCreateString(nil, uuid) as String, profileID: key,
                     factory: factory, custom: custom)
    }

    static func read(_ id: CGDirectDisplayID) -> State? {
        guard id != 0, CGDisplayIsOnline(id) != 0, CGDisplayIsActive(id) != 0,
              CGDisplayIsInMirrorSet(id) == 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              CGDisplayGetDisplayIDFromUUID(uuid) == id,
              let info = ColorSyncDeviceCopyDeviceInfo("mntr" as CFString,
                                                      uuid)?.takeRetainedValue() as? [String: Any] else { return nil }
        return decode(info, uuid: uuid)
    }

    static func available() -> [Option] {
        var options = [URL: String]()
        withUnsafeMutablePointer(to: &options) { pointer in
            ColorSyncIterateInstalledProfiles({ dict, context in
                guard let info = dict as? [String: Any],
                      info["com.apple.ColorSync.ProfileClass"] as? String == "mntr",
                      info["com.apple.ColorSync.ProfileColorSpace"] as? String == "RGB ",
                      let url = info["com.apple.ColorSync.ProfileURL"] as? URL,
                      url.isFileURL, let context else { return true }
                let name = info["com.apple.ColorSync.ProfileDescription"] as? String
                context.assumingMemoryBound(to: [URL: String].self).pointee[url] = name ?? url.lastPathComponent
                return true
            }, nil, pointer, nil)
        }
        let names = Dictionary(grouping: options.keys, by: { options[$0] ?? $0.lastPathComponent })
        return options.map { url, name in
            Option(name: names[name]?.count == 1 ? name : "\(name) · \(url.path)", url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func valid(_ url: URL) -> Bool {
        guard url.isFileURL, let profile = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue(),
              ColorSyncProfileVerify(profile, nil, nil),
              let header = ColorSyncProfileCopyHeader(profile)?.takeRetainedValue() as Data?,
              header.count >= 128 else { return false }
        // ColorSyncProfileCopyHeader returns native-endian fields, unlike the ICC file.
        return header.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) == 0x6D6E7472 &&
            $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) == 0x52474220
        }
    }

    // DeviceCopyDeviceInfo resolves inherited overrides too. Only the iterator
    // reports profile scope. Do not turn a global override into a local one on undo.
    static func localOverride(_ state: State) -> Bool {
        guard state.custom != nil else { return true }
        var query = (state, false)
        withUnsafeMutablePointer(to: &query) { pointer in
            ColorSyncIterateDeviceProfiles({ dict, context in
                guard let context, let info = dict as? [String: Any] else { return true }
                let q = context.assumingMemoryBound(to: (State, Bool).self)
                let target = q.pointee.0
                guard info["DeviceClass"] as? String == "mntr",
                      info["DeviceProfileIsFactory"] as? Bool == false,
                      info["DeviceProfileIsCurrent"] as? Bool == true,
                      info["DeviceProfileID"] as? String == target.profileID,
                      info["DeviceProfileURL"] as? URL == target.custom,
                      let uuid = info["DeviceID"], CFEqual(uuid as CFTypeRef,
                          CFUUIDCreateFromString(nil, target.uuid as CFString)) else { return true }
                q.pointee.1 = info["ProfileUserScope"] as? String == kCFPreferencesCurrentUser as String &&
                    info["ProfileHostScope"] as? String == kCFPreferencesCurrentHost as String
                return false
            }, pointer)
        }
        return query.1
    }

    @MainActor static func set(_ url: URL?, on id: CGDirectDisplayID, expected: State) throws -> State {
        guard read(id) == expected else { throw Failure.changed }
        if url == expected.custom { return expected }
        return try commit(url,on:id,expected:expected)
    }

    // Reassert only an existing, host-local assignment. Never manufacture an
    // override from a factory profile, or clear an inherited assignment.
    @MainActor static func reapply(_ expected: State, on id: CGDirectDisplayID, device: Data) throws {
        guard let url = expected.custom, read(id) == expected, CGDisplayIsBuiltin(id) == 0,
              CGDisplayIsAsleep(id) == 0, let profile = ColorSyncProfileCreateWithDisplayID(id)?.takeRetainedValue(),
              let current = ColorSyncProfileCopyData(profile,nil)?.takeRetainedValue() as Data?,
              current == device, (try? Data(contentsOf:url)) == device,
              let srgb = CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() as Data?,
              device != srgb, CGDisplayCopyColorSpace(id).copyICCData() as Data? == srgb else {
            throw Failure.changed
        }
        _ = try commit(url,on:id,expected:expected)
    }

    @MainActor private static func commit(_ url: URL?, on id: CGDirectDisplayID, expected: State) throws -> State {
        guard Set([url, expected.current, expected.factory].compactMap({ $0 })).allSatisfy(valid) else {
            throw Failure.invalidProfile
        }
        guard localOverride(expected) else { throw Failure.unsupportedScope }
        #if XE_GUI
        guard DisplayProfilesControl.allowed(id) else { throw Failure.changed }
        #endif
        guard let uuid = CFUUIDCreateFromString(nil, expected.uuid as CFString),
              read(id) == expected else { throw Failure.changed }
        guard ColorSyncDeviceSetCustomProfiles("mntr" as CFString,
                                               uuid, expected.request(url)) else { throw Failure.rejected }
        guard let applied = read(id), applied == expected.replacing(url) else { throw Failure.unverified }
        return applied
    }
}

#if XE_GUI
import SwiftUI

@MainActor struct DisplayProfilesControl: View {
    let displayID: CGDirectDisplayID
    let lang: Lang
    @ObservedObject private var warmth = WhitePointState.shared
    @State private var snapshot: DisplayProfiles.State?
    @State private var options = [DisplayProfiles.Option]()
    @State private var message = ""
    private static var undo = [String: (original: DisplayProfiles.State, applied: DisplayProfiles.State)]()

    static func allowed(_ id: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsAsleep(id) == 0, !WhitePointState.shared.isWarm(id), !LAN.shared.busy,
              !DisplayPreview.shared.blocked, !DisplayScenes.shared.busy,
              !DisplayResolution.isLANDesktop(id),
              CGDisplayIsBuiltin(id) != 0 || VolumeDisplay.current(id) != nil else { return false }
        let screens = DisplayResolution.listScreens()
        guard let screen = screens.first(where: { $0.id == id }), screen.role == .independent,
              DisplayResolution.panelKey(screen, in: screens) != nil else { return false }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let state = snapshot {
                HStack {
                    Text("ICC")
                    Menu {
                        Button(lang.t("恢复出厂配置", "Use factory profile")) { apply(nil, state) }
                            .disabled(state.custom == nil)
                        Divider()
                        ForEach(options, id: \.url) { option in
                            Button { apply(option.url, state) } label: {
                                if option.url == state.current { Label(option.name, systemImage: "checkmark") }
                                else { Text(verbatim: option.name) }
                            }.disabled(option.url == state.current)
                        }
                    } label: {
                        Text(verbatim: options.first { $0.url == state.current }?.name ??
                            state.current?.deletingPathExtension().lastPathComponent ?? "—").lineLimit(1)
                    }
                    if let record = Self.undo[state.uuid], record.applied == state {
                        Button(lang.t("撤销", "Undo")) { apply(record.original.custom, state, undoing: true) }
                    }
                }.disabled(warmth.isWarm(displayID))
            }
            if !message.isEmpty { Text(verbatim: message).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { refresh() }
        .onChange(of: displayID) { message = ""; refresh() }
        .onReceive(DistributedNotificationCenter.default().publisher(for:
            Notification.Name("com.apple.ColorSync.DisplayProfileNotification"))) { _ in refresh() }
        .onReceive(DistributedNotificationCenter.default().publisher(for:
            Notification.Name("com.apple.ColorSync.ProfileRepositoryChangeNotification"))) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
    }

    private func refresh() {
        snapshot = DisplayProfiles.read(displayID)
        if let snapshot, let record = Self.undo[snapshot.uuid], record.applied != snapshot {
            Self.undo.removeValue(forKey: snapshot.uuid)
        }
        options = DisplayProfiles.available().filter { $0.url != snapshot?.factory || $0.url == snapshot?.current }
    }

    private func apply(_ url: URL?, _ state: DisplayProfiles.State, undoing: Bool = false) {
        message = ""
        do {
            let previous = Self.undo[state.uuid]
            let original = previous?.applied == state ? previous?.original ?? state : state
            let applied = try DisplayProfiles.set(url, on: displayID, expected: state)
            Self.undo[state.uuid] = undoing || applied == original ? nil : (original, applied)
        } catch {
            message = lang.t("未能确认 ICC 配置，请检查系统设置。", "ICC change unconfirmed. Check System Settings.")
        }
        refresh()
    }
}
#endif
