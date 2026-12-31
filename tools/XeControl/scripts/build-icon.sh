#!/bin/bash
# Assemble the editable Icon Composer document from the approved 1024px master.
set -euo pipefail
app=$1
work=$2
icon="$work/AppIcon.icon"
mkdir -p "$icon/Assets"
cp Artwork/icon.json "$icon/icon.json"
iconutil -c iconset XeControl.app/Contents/Resources/AppIcon.icns -o "$work/source.iconset"
cp "$work/source.iconset/icon_512x512@2x.png" "$icon/Assets/Artwork.png"
xcrun actool "$icon" --compile "$app/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --target-device mac --app-icon AppIcon \
    --output-partial-info-plist "$work/composer.plist" --warnings --errors
for key in CFBundleIconFile CFBundleIconName; do
    [[ $(plutil -extract "$key" raw "$work/composer.plist") == AppIcon ]]
done
[[ -s "$app/Resources/AppIcon.icns" && -s "$app/Resources/Assets.car" ]]
