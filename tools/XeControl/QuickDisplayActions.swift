import AppKit
import SwiftUI

/// Menu items and system-wide hot keys use the same physical display and preview safeguards.
@MainActor enum QuickDisplayActions {
    static var showGraphics: () -> Void = {}
    private static var feedback: NSPanel?
    private static var dismissal: Task<Void, Never>?

    private static func notify(_ text: String, on id: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return }
        dismissal?.cancel()
        feedback?.orderOut(nil)
        let view = NSHostingView(rootView: Text(text).font(.headline).multilineTextAlignment(.center)
            .padding(.horizontal,18).padding(.vertical,11).frame(maxWidth:360)
            .fixedSize(horizontal:false,vertical:true).background(.regularMaterial,in:Capsule()))
        let panel = NSPanel(contentRect: CGRect(origin:.zero,size:view.fittingSize),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.contentView = view
        panel.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX - panel.frame.width/2,
                                     y:screen.visibleFrame.minY+50))
        panel.orderFrontRegardless()
        feedback = panel
        dismissal = Task {
            do { try await Task.sleep(for:.seconds(1.65)) } catch { return }
            feedback?.orderOut(nil)
            feedback = nil
        }
    }

    static func run(_ action: QuickDisplayAction, displayID id: CGDirectDisplayID, lang: Lang) {
        let preview = DisplayPreview.shared
        let t = lang.t
        let panels = DisplayHotKeyPanel.live()
        guard !preview.blocked, !DisplayScenes.shared.busy,
              let key = panels.first(where: { $0.id == id })?.key,
              DisplayHotKeyPanel.resolve(panels, target: key, point: nil, window: nil) == id,
              let display = ScreenDimming.shared.desktops.first(where:{ $0.id == id && !$0.mirrored }),
              CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0, !DisplayResolution.isLANDesktop(id)
        else { notify(t("当前无法调节此屏幕","Display unavailable or preview active"),on:id); return }
        func stillCurrent() -> Bool {
            ScreenDimming.shared.desktops.contains(display) &&
                DisplayHotKeyPanel.resolve(DisplayHotKeyPanel.live(), target: key, point: nil, window: nil) == id
        }
        switch action {
        case .brighter, .dimmer:
            Task {
                guard stillCurrent() else { return }
                let light = DisplayLight.shared
                light.refreshSystemLevel(id)
                if light.reading(id) == nil {
                    await light.refresh()
                    guard stillCurrent() else { return }
                }
                guard !preview.blocked, !DisplayScenes.shared.busy,
                      var value = light.edits.target(id) ?? light.reading(id),
                      !light.scanning, !light.busy || light.adjusting, light.writeFailures[id] == nil else {
                    notify(t("请在图形与显示中重新检测亮度","Rescan brightness in Graphics & Display"),on:id)
                    return
                }
                let minimum = value.channel == .software ? ScreenDimming.minimum : 0
                value.percent = min(100,max(minimum,value.percent + (action == .brighter ? 5 : -5)))
                light.change(value,on:display)
                await light.waitForAdjustment()
                guard stillCurrent() else { return }
                if let actual = light.reading(id), light.writeFailures[id] == nil {
                    notify(t("亮度","Brightness") + "  \(actual.percent)%",on:id)
                } else {
                    notify(t("无法确认屏幕亮度","Brightness change unconfirmed"),on:id)
                }
            }
        case .volumeUp, .volumeDown, .mute:
            guard CGDisplayIsBuiltin(id) == 0 else {
                notify(t("请用系统音量键调节内置扬声器","Use the system volume keys for built-in speakers"),on:id)
                return
            }
            let step = action == .mute ? 0 : action == .volumeUp ? 5 : -5
            Task {
                guard !preview.blocked, !DisplayScenes.shared.busy, stillCurrent() else { return }
                let error = await DisplayVolume.shared.adjust(displayID:id,delta:step,lang:lang)
                guard stillCurrent() else { return }
                let result = DisplayVolume.shared.states[id]
                if let error { notify(error,on:id) }
                else if step == 0, let muted = result?.muted {
                    notify(muted ? t("已静音","Muted") : t("已取消静音","Unmuted"),on:id)
                } else if let percent = result?.volume?.percent {
                    notify(t("音量","Volume") + "  \(percent)%",on:id)
                }
            }
        case .hidpi, .nextFavorite:
            let screens = preview.visibleScreens()
            guard !LAN.shared.busy, !DisplayLight.shared.adjusting, !DisplayLight.shared.busy,
                  let screen = screens.first(where:{ $0.id == id && $0.role == .independent }),
                  DisplayResolution.panelKey(screen,in:screens) == key, preview.canChoose(on:screen) else {
                notify(t("当前无法切换显示模式","Display mode cannot be changed right now"),on:id)
                return
            }
            if action == .hidpi {
                guard preview.densityAvailable(on:screen) else {
                    notify(t("当前尺寸没有另一档清晰度","No alternate scale at this size"),on:id)
                    return
                }
                preview.setDensity(!preview.density(on:screen),on:screen,inventory:screens,lang:lang)
            } else {
                let rows = preview.favoriteRows(on:screen)
                guard !rows.isEmpty else {
                    notify(t("请先收藏此屏幕的分辨率","Add a favorite resolution on this display first"),on:id)
                    return
                }
                let index = rows.firstIndex { preview.selected($0,on:screen) }
                let row = rows[((index ?? -1) + 1) % rows.count]
                guard !preview.selected(row,on:screen) else {
                    notify(t("已是唯一收藏的档位","Already using the only favorite"),on:id)
                    return
                }
                preview.chooseFavorite(row,on:screen,lang:lang)
            }
            DisplayConfirmation.present(lang,on:id)
        }
    }
}
