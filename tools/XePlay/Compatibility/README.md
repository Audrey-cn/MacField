# XePlay Direct · Wine 11.23 / DXMT v0.81

Wine 配置需要 GNU Bison 3.0 或更新版本。将它的 `bin` 目录放在 `PATH` 前端，或通过 `BISON` 指定可执行文件。Wine configure requires GNU Bison 3.0 or later. Put its `bin` directory first on `PATH` or set `BISON` to the executable.

在 Intel macOS 26 上安装 Xcode 命令行工具、Python 3.9+ 和 Wine 配置所需的本地构建工具。使用干净、未配置的 [Wine 11.23 源码](https://github.com/wine-mirror/wine/tree/wine-11.23)、同版 Wine Devel x86_64 运行目录（含 `lib/wine/x86_64-unix`）、[DXMT v0.81 源码及解压后的发行包](https://github.com/3Shain/dxmt/releases/tag/v0.81)（含 `x86_64-unix/winemetal.so`）。请自行核对版本。输出目录的父目录须已存在，输出目录须为新路径。

On Intel macOS 26, install Xcode Command Line Tools, Python 3.9+ and Wine's local build dependencies. Supply the clean, unconfigured Wine 11.23 source, the matching Wine Devel x86_64 runtime root containing `lib/wine/x86_64-unix`, and DXMT v0.81 source and unpacked release containing `x86_64-unix/winemetal.so`. Verify the versions before building. Choose a new output path under an existing directory.

```sh
bash build.sh "$WINE_SOURCE" "$WINE_ROOT" "$DXMT_SOURCE" "$DXMT_RELEASE" "$OUT_DIR"
```

脚本在临时副本中编译、签名并校验两个模块。只在独立 Wine 副本的 `lib/wine/x86_64-unix` 中使用生成的 `winemac.so` 和 `winemetal.so`。同目录保留 DXMT 发行包原版 `winemetal.so` 的副本，命名为 `dxmt-airconv.so`，提供 SM50 编译入口。回退时移除独立副本即可。

The builder compiles, ad hoc signs and verifies both modules in temporary storage. Use the generated `winemac.so` and `winemetal.so` only in a separate Wine copy under `lib/wine/x86_64-unix`. Keep a copy of the original DXMT release's `winemetal.so` there as `dxmt-airconv.so` for SM50 compilation. Discard the separate copy to roll back.

`XE_DXMT_INTEL_ONLY=1` 仅枚举名称含 `Intel(R) TGL` 的设备。无匹配时返回空列表。默认保留原有枚举。Direct 模式可接受 `XE_DXMT_DAILY=1`，始终关闭帧采集。只运行可信程序。

Set `XE_DXMT_INTEL_ONLY=1` to list only devices whose names contain `Intel(R) TGL`. No match yields an empty list. The default preserves device enumeration. Direct accepts `XE_DXMT_DAILY=1` and always runs without frame capture. Use trusted executables only.

## 来源 / Provenance

- [DXMT sampler](https://github.com/3Shain/dxmt/blob/v0.81/src/winemetal/unix/winemetal_unix.c#L198) · 单槽编码后复读零值 ID，仅在两值一致时采用。Encode a zero-ID sampler in one slot and accept the reread ID only if it matches the encoded value.
- [Wine surface](https://github.com/wine-mirror/wine/blob/wine-11.23/dlls/winemac.drv/surface.c#L176) · 取 drawable 前恢复对应客户表面。Present the matching client surface before acquiring a drawable.
- [DXMT cache](https://github.com/3Shain/dxmt/blob/v0.81/src/winemetal/unix/cache.c) · 为本地缓存类改名，避免与发行包重复注册。Rename local cache classes to avoid duplicate Objective-C registration by the release.

本目录按 LGPL-2.1-or-later 提供。生成的源码保留上游声明。This directory uses [LGPL-2.1-or-later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). Generated source retains upstream notices.
