#!/bin/bash
# Shared library and host objects for the dashboard and the standalone test harness.
set -euo pipefail
arch=$1
out=$2
case "$arch" in arm64|x86_64) ;; *) exit 2;; esac
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$(dirname "$0")"
sdk=$(xcrun --sdk macosx --show-sdk-path)
for module in ImageOps Render; do
    xcrun -sdk macosx metal -isysroot "$sdk" -std=macos-metal2.4 -mmacosx-version-min=14.0 \
        -fno-fast-math -Wall -Wextra -Werror -c "../$module/$module.metal" -o "$out/$module.air"
done
xcrun -sdk macosx metallib "$out/ImageOps.air" "$out/Render.air" -o "$out/Studio.metallib"
for file in Frame ../ImageOps/ImageOps ../Render/Render; do
    xcrun clang++ -arch "$arch" -std=c++17 -fobjc-arc -Wall -Wextra -Werror -O2 \
        -mmacosx-version-min=14.0 -c "$file.mm" -o "$out/$(basename "$file").o"
done
