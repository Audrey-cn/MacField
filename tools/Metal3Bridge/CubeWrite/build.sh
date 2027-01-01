#!/bin/bash
# Build the opt-in Intel library and two independent Metal clients. No installation.
set -euo pipefail
[[ $# = 1 && "$1" = /* && ! -e "$1" ]] || {
    echo 'Usage: bash build.sh /absolute/path/to/new-build-directory' >&2
    exit 2
}
out=$1
cd "$(dirname "$0")"
mkdir -m 700 "$out"
opts=(-arch x86_64 -std=c++17 -O2 -Wall -Wextra -Werror -fobjc-arc
      -mmacosx-version-min=14.0 -framework Foundation -framework Metal)
xcrun clang++ "${opts[@]}" -fvisibility=hidden -dynamiclib -framework IOKit \
    -install_name @rpath/MacFieldCube.dylib SkyCubeBridge.mm -o "$out/MacFieldCube.dylib"
for name in SkyCubeArray SkyCubeBindings; do
    xcrun clang++ "${opts[@]}" "$name.mm" -o "$out/$name"
done
for name in MacFieldCube.dylib SkyCubeArray SkyCubeBindings; do
    codesign --pagesize 4096 -fs - "$out/$name"
    codesign --verify --strict "$out/$name"
done
