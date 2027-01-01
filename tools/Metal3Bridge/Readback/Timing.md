# 回读计时 / Readback timing

[计时程序](timing.mm)采用 GPL-2.0-or-later。使用公开 Metal API 和本目录的 Readback 库。目标是 macOS 26 构建 25G342 的 UHD 770（8086:a780，修订 04）。在本目录编译，逐条运行。若已安装实验驱动，环境变量对本次进程关闭自动回读。遇到重置、超时或非零退出立即停止。

The [timing probe](timing.mm) is GPL-2.0-or-later. It uses public Metal APIs and the local Readback library. The target is UHD 770 (8086:a780 rev 04) on macOS 26 build 25G342. Build here and run one command at a time. The environment variable disables automatic routing for this process if the experimental driver is installed. Stop on a reset, timeout or nonzero exit.

```sh
xcrun clang++ -arch x86_64 -O2 -std=c++17 -fobjc-arc -Wall -Wextra -Werror \
  -mmacosx-version-min=26.0 Readback.mm timing.mm -framework Metal -framework Foundation \
  -framework IOKit -o /tmp/mf-timing
XE_READBACK_SYNC_DISABLE=1 /tmp/mf-timing --small --native
XE_READBACK_SYNC_DISABLE=1 /tmp/mf-timing --small
XE_READBACK_SYNC_DISABLE=1 /tmp/mf-timing --small --staged --native
XE_READBACK_SYNC_DISABLE=1 /tmp/mf-timing --small --staged
```

`--small` 为 64×32，默认 512×512 超出 128 KiB 上限。每组只改变 `--native`，在原生纹理复制和库调用之间切换。加 `--staged` 时两组都先写私有缓冲区，再用独立 blit 编码器复制到共享输出。库模式两段都调用库并校验路径，原生模式两段都使用 Metal 原生复制。每帧改变蓝色通道，逐像素核对实际输出。

`--small` selects 64×32. The default 512×512 exceeds the 128 KiB limit. Toggle only `--native` within a pair to compare a Metal texture copy with the library call. With `--staged`, both modes write to a private buffer and use a separate blit encoder to copy into shared output. Library mode checks the route on both legs. Native mode uses the original Metal APIs on both. The blue channel changes on each frame and every output pixel is checked.

首行 JSON 给出配置，随后 3 帧预热、20 帧测量。每帧记录实际路径和错误像素数。小块库调用首帧为 `allocated`，其余为 `reused`。原生与大块复制为 `direct`。分别计算测量帧的中位数。`wall_us` 从创建命令缓冲区计至完成等待返回，`gpu_us` 覆盖整条命令，时间戳缺失时为 `null`。两项均包含绘制，无法据此判断具体 GPU 引擎。

The first JSON line describes the configuration, followed by 3 warmups and 20 measured frames. Each frame reports the actual route and pixel mismatches. Small library copies start with `allocated` and continue with `reused`. Native and large copies report `direct`. Compare medians over measured frames only. `wall_us` spans command buffer creation through completion wait. `gpu_us` spans the whole command buffer and is `null` when timestamps are unavailable. Both include rendering and neither identifies the GPU engine.
