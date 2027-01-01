#!/bin/bash
set -euo pipefail
umask 077
if [[ $# != 1 || -z $1 ]]; then
    echo "Usage: build.sh OUT_DIR | /path/to/XePlay Direct.app" >&2
    exit 64
fi
here=$(cd "$(dirname "$0")" && pwd -P)
output=$1
[[ $output == /* ]] || output=$PWD/$output
[[ $output == *.app ]] || output="${output%/}/XePlay Direct.app"
[[ ! -e $output && ! -L $output ]] || { echo "Output already exists" >&2; exit 1; }
parent=$(dirname "$output")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.xeplay-app.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/XePlay Direct.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>cn.audrey.XePlay.Direct</string>
    <key>CFBundleName</key><string>XePlay Direct</string>
    <key>CFBundleExecutable</key><string>XePlayDirect</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
binary="$app/Contents/MacOS/XePlayDirect"
xcrun clang -arch x86_64 -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror \
    -framework Cocoa -framework UniformTypeIdentifiers "$here/XePlayDirect.m" -o "$binary"
[[ $(lipo -archs "$binary") == x86_64 ]]
codesign --pagesize 4096 -fs - "$app"
codesign --verify --strict "$app"
mv -n "$app" "$output"
[[ ! -e $app ]]
