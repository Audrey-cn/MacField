#!/bin/bash
# Build both bridge variants and three independent Metal clients. No installation.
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
# A host loads while Metal is enumerating devices. Its object must never
# include the standalone constructor that calls MTLCopyAllDevices.
xcrun clang++ -arch x86_64 -std=c++17 -O2 -Wall -Wextra -Werror -fobjc-arc \
    -mmacosx-version-min=14.0 -fvisibility=hidden -DXE_CUBE_SYSTEM \
    -c SkyCubeBridge.mm -o "$out/CubeWrite.o"
symbols=$(nm "$out/CubeWrite.o")
[[ $symbols == *" _xeInstallCubeSourceHooks"* && $symbols != *"_MTLCopyAllDevices"* ]]
for name in SkyCubeArray SkyCubeBindings CubeSystemCheck; do
    xcrun clang++ "${opts[@]}" "$name.mm" -o "$out/$name"
done
for name in MacFieldCube.dylib SkyCubeArray SkyCubeBindings CubeSystemCheck; do
    codesign --pagesize 4096 -fs - "$out/$name"
    codesign --verify --strict "$out/$name"
done
