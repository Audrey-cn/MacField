#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
set -euo pipefail
umask 077
unset CDPATH
if [[ $# != 5 || -z $5 ]]; then
    echo "Usage: bash build.sh WINE_SOURCE WINE_ROOT DXMT_SOURCE DXMT_RELEASE OUT_DIR" >&2
    exit 64
fi
here=$(cd "$(dirname "$0")" && pwd -P)
source_tree=$(cd "$1" && pwd -P)
wine=$(cd "$2/lib/wine/x86_64-unix" && pwd -P)
dxmt=$(cd "$3" && pwd -P)
release=$(cd "$4/x86_64-unix" && pwd -P)
for file in "$source_tree/configure" "$wine/ntdll.so" "$wine/win32u.so" \
    "$dxmt/src/winemetal/unix/cache.c" "$release/winemetal.so"; do
    if [[ ! -f $file ]]; then
        echo "Missing dependency: $file" >&2
        exit 1
    fi
done
if ! grep -Eq '(^|[[:space:]])11[.]23$' "$source_tree/VERSION" || [[ -e $source_tree/Makefile ]]; then
    echo "Use a clean, unconfigured Wine 11.23 source tree" >&2
    exit 1
fi
if [[ -e $5 || -L $5 ]]; then
    echo "OUT_DIR must be new" >&2
    exit 1
fi
destination="$(cd "$(dirname "$5")" && pwd -P)/$(basename "$5")"
work=$(mktemp -d /private/tmp/xeplay-build.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
out="$work/modules"
mkdir "$out"
python3 -B "$here/prepare.py" "$dxmt" "$work/local.m"
export MACOSX_DEPLOYMENT_TARGET=26.0

# Configure and compile in a disposable copy, keeping the supplied tree intact.
cp -R "$source_tree" "$work/wine"
cd "$work/wine"
CC="clang -arch x86_64" CXX="clang++ -arch x86_64" \
    arch -x86_64 /bin/sh ./configure --enable-win64 --enable-archs=none --without-x \
    --without-freetype --disable-tests --without-gstreamer --without-ffmpeg --without-vulkan
objects=()
while IFS= read -r obj; do objects+=("$obj"); done < <(
    sed -n '/^dlls\/winemac.drv\/winemac.so: /,/dlls\/ntdll\/ntdll.so/p' Makefile |
        grep -Eo 'dlls/winemac[.]drv/[a-z_]+[.]o'
)
[[ ${#objects[@]} -gt 0 ]]
arch -x86_64 make -j4 "${objects[@]}"
clang -arch x86_64 -O2 -fvisibility=hidden -fPIC -Wall -Wextra -Werror -Wno-unused-parameter \
    -Idlls/winemac.drv -Iinclude -D__WINESRC__ -DWINE_UNIX_LIB -c "$here/DXMTWineView.c" -o "$out/view.o"
flags=(-arch x86_64 -dynamiclib -Wl,-headerpad_max_install_names -Wl,-rpath,@loader_path/../../ -Wl,-rpath,@loader_path/)
clang "${flags[@]}" -install_name winemac.so -o "$out/winemac.so" "${objects[@]}" "$out/view.o" \
    "$wine/ntdll.so" "$wine/win32u.so" -framework Accelerate -framework AppKit -framework Carbon \
    -framework Foundation -framework IOKit -framework IOSurface -framework Metal -framework OpenGL \
    -framework QuartzCore -framework Security
install_name_tool -change ntdll.so @rpath/ntdll.so -change win32u.so @rpath/win32u.so "$out/winemac.so"

# Reuse only the release's exported SM50 compiler functions. Do not edit the original.
cd "$dxmt"
native=src/winemetal/unix
# dxmt-airconv.so also registers the release's Objective-C cache classes.
# Keep the Unix entry points but give our two implementations private names.
clang "${flags[@]}" -install_name @rpath/dxmt-local.so -fblocks -fno-objc-arc -DNDEBUG -O2 -ObjC \
    -DCacheReader=XePlayCacheReader -DCacheWriter=XePlayCacheWriter \
    -I"$here" -I"$native" -Isrc/airconv -Iinclude -Isrc/winemetal -Isrc "$work/local.m" "$native/cache.c" \
    "$out/winemac.so" "$wine/ntdll.so" "$release/winemetal.so" -framework MetalFX -framework Metal \
    -framework Foundation -framework CoreFoundation -framework QuartzCore -framework ColorSync \
    -framework Cocoa -framework CoreGraphics -lsqlite3 -o "$out/winemetal.so"
install_name_tool -change winemac.so @rpath/winemac.so -change ntdll.so @rpath/ntdll.so \
    -change @rpath/winemetal.so @loader_path/dxmt-airconv.so "$out/winemetal.so"
for lib in "$out/winemac.so" "$out/winemetal.so"; do
    codesign --pagesize 4096 -fs - "$lib"
    codesign --verify --strict "$lib"
done
dependencies=$(otool -L "$out/winemetal.so")
for name in @rpath/winemac.so @rpath/ntdll.so @loader_path/dxmt-airconv.so; do
    if [[ $dependencies != *"$name ("* ]]; then
        echo "Missing runtime dependency: $name" >&2
        exit 1
    fi
done
mkdir "$destination"
if ! cp "$out/winemac.so" "$out/winemetal.so" "$destination/"; then
    rm -f "$destination/winemac.so" "$destination/winemetal.so"
    rmdir "$destination"
    exit 1
fi
