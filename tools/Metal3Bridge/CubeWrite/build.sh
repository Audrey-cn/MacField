#!/bin/bash
# Build both bridge variants and three independent Metal clients. No installation.
set -euo pipefail
[[ ( $# = 1 || ( $# = 2 && $2 = --metallib ) ) && "$1" = /* && ! -e "$1" ]] || {
    echo 'Usage: bash build.sh /absolute/path/to/new-build-directory [--metallib]' >&2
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
[[ $symbols == *" _xeInstallCubeViewHooks"* && $symbols != *"_MTLCopyAllDevices"* ]]
for name in SkyCubeArray SkyCubeBindings CubeSystemCheck; do
    xcrun clang++ "${opts[@]}" "$name.mm" -o "$out/$name"
done
for name in MacFieldCube.dylib SkyCubeArray SkyCubeBindings CubeSystemCheck; do
    codesign --pagesize 4096 -fs - "$out/$name"
    codesign --verify --strict "$out/$name"
done

if [[ ${2:-} = --metallib ]]; then
    # Derive offline and runtime shaders from exactly the same MSL.
    python3 -B - "$out" <<'PY'
from pathlib import Path
import sys
for name in ('SkyCubeArray','SkyCubeBindings'):
    text = Path(name+'.mm').read_text()
    start = text.index('R"(') + 3
    (Path(sys.argv[1])/(name+'.metal')).write_text(text[start:text.index(')";',start)])
PY
    cp CubeSpecial.metal "$out/"
    metal=(xcrun -sdk macosx metal)
    lib=(xcrun -sdk macosx metallib)
    if ! "${metal[@]}" -v >/dev/null 2>&1; then
        component=$(xcodebuild -showComponent MetalToolchain | sed -n 's/^Toolchain Search Path: //p')
        test -n "$component"
        metal=("$component/Metal.xctoolchain/usr/bin/metal")
        lib=("$component/Metal.xctoolchain/usr/bin/metallib")
    fi
    for name in SkyCubeArray SkyCubeBindings CubeSpecial; do
        "${metal[@]}" -std=metal3.1 -mmacosx-version-min=14.0 -fmodules-cache-path="$out/cache" \
            -c "$out/$name.metal" -o "$out/$name.air"
        "${lib[@]}" "$out/$name.air" -o "$out/$name.metallib"
    done
    xcrun clang++ "${opts[@]}" CubeSpecial.mm -o "$out/CubeSpecial"
    codesign --pagesize 4096 -fs - "$out/CubeSpecial"
    codesign --verify --strict "$out/CubeSpecial"
fi
