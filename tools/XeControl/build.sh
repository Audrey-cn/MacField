#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
arch=$(uname -m)
if [[ $# == 1 && $1 == --dev ]]; then
    mode=dev
    identity=local.xecontrol.dev
    name="XeControl Dev"
elif [[ $# == 2 && $1 == --beta && ( $2 == arm64 || $2 == x86_64 ) ]]; then
    mode=beta
    arch=$2
    identity=io.github.audrey-cn.XeControl.beta
    name="XeControl Beta"
else
    echo 'Usage: build.sh --dev | --beta arm64|x86_64' >&2
    exit 2
fi
mkdir -p .cache
out=$(mktemp -d "$PWD/.cache/$mode-$arch.XXXXXXXX")
work=$(mktemp -d "${TMPDIR:-/tmp}/xe-build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$out/XeControl.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
version=$(awk -F'"' '/static let version = / {print $2}' XeRelease.swift)
build=$(awk '/static let build = / {print $5}' XeRelease.swift)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>XeControl</string>
<key>CFBundleIdentifier</key><string>$identity</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSBonjourServices</key><array><string>_xecontrol-display._tcp</string><string>_xecontrol-peer._tcp</string></array>
<key>NSAudioCaptureUsageDescription</key><string>在你选择接收端或两端播放时，共享本机系统声音。Share system sound with the receiving Mac during screen sharing.</string>
<key>NSLocalNetworkUsageDescription</key><string>在局域网中发现附近的 Mac，用于镜像、扩展桌面和窗口共享。Discover nearby Macs for mirroring, desktop extension and window sharing.</string>
</dict></plist>
PLIST
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
export SDKROOT="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
export TMPDIR="$work"
bash scripts/build-icon.sh "$app" "$work"
clang++ -arch "$arch" -mmacosx-version-min=14.0 -std=c++17 -Wall -Wextra -Werror -c Topology.cpp -o "$work/topology-$arch.o"
studio="../Metal3Bridge/Studio"
objects="$work/studio-$arch"
bash "$studio/objects.sh" "$arch" "$objects"
cp "$objects/Studio.metallib" "$app/Resources/"
digest() { shasum -a256 "$1" | cut -c 1-64; }
ccs=""
pins="$work/PackageIdentity-$arch.swift"
cli=""
source ./intents.sh
for product in cli gui; do
    intent_flags=()
    cat >"$pins" <<SWIFT
enum PackageIdentity {
    static let studio = "$(digest "$objects/Studio.metallib")"
    static let ccs = "$ccs"
    static let cli = "$cli"
}
SWIFT
    header=Topology.h
    link=(-framework IOKit)
    entry=(main.swift)
    if [[ $product == gui ]]; then
        header=StudioBridge.h
        xe_intent_flags "$work"
        clang++ -arch "$arch" -mmacosx-version-min=14.0 -std=c++17 -Wall -Wextra -Werror -fobjc-arc -c LANDesktop.mm -o "$work/lan-$arch.o"
        link+=("$work/lan-$arch.o" "$objects/Frame.o" "$objects/ImageOps.o" "$objects/Render.o" -framework Metal -framework ImageIO -framework AppKit -framework Network -framework UserNotifications -framework ScreenCaptureKit -framework VideoToolbox -framework CoreMedia -framework AVFoundation -lz)
        entry=("$studio/Studio.swift" -D XE_CONTROL -D XE_GUI -parse-as-library Dashboard.swift ScreenDimming.swift ControlCenter.swift ActionCenter.swift PowerJournal.swift Maintenance.swift AppFocus.swift Optimization.swift Journey.swift QuickDisplayActions.swift QuickDisplayMenu.swift DisplayHotKeys.swift DisplayAutomation.swift DisplayVolume.swift DisplayWhitePoint.swift DisplayColor.swift DisplayProfiles.swift DisplayHDR.swift Workbench.swift WorkloadReview.swift DeviceCheckView.swift SchedulerView.swift RenderIncident.swift DisplayPreview.swift DisplayLayout.swift DisplayScenes.swift DisplayScenesCard.swift Experience.swift InvitationNotifications.swift LanDisplay.swift LanShareSource.swift LanViewerModes.swift LanPeerIndex.swift LanLinkHealth.swift LanMediaClock.swift LanVideoPacing.swift LanSoundInput.swift LanSoundPlayer.swift EFIInspection.swift EFIManagerView.swift CapabilityView.swift Overview.swift Trends.swift CheckupView.swift AssistantEvidence.swift MenuMetrics.swift Bench.swift)
    fi
    output="$work/$product-$arch"
    swift-frontend -swift-version 6 -strict-concurrency=complete -warnings-as-errors -plugin-path "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" -plugin-path "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins" -emit-object -target "$arch-apple-macos14.0" -sdk "$SDKROOT" \
        -module-name XeControl -module-cache-path "$work/$arch" -import-objc-header "$header" \
        -D XE_PACKAGED ${intent_flags[@]+"${intent_flags[@]}"} "$pins" Hardware.swift Peripheral.swift DeviceCheck.swift MediaAudit.swift GraphicsMemory.swift Capabilities.swift XeRelease.swift Telemetry.swift Workshop.swift Power.swift Checkup.swift "${entry[@]}" -o "$output.o"
    clang++ -arch "$arch" -mmacosx-version-min=14.0 "$output.o" "$work/topology-$arch.o" \
        "${link[@]}" -L"$SDKROOT/usr/lib/swift" -lswiftCore -o "$output"
    if [[ "$product" == cli ]]; then
        cp "$output" "$out/xecontrol"
        codesign --pagesize 4096 --force --sign - "$out/xecontrol"
        cli=$(digest "$out/xecontrol")
    fi
done
cp "$work/gui-$arch" "$app/MacOS/XeControl"
xe_intent_metadata "$work" "$app/Resources" "$arch" "${entry[@]}"
codesign --pagesize 4096 --force --sign - "$out/XeControl.app"
codesign --verify --deep --strict "$out/XeControl.app"
echo "XeControl $mode ($arch) $out"
