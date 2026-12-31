# Panasonic CF-SV1 · Tiger Lake

[English](README.en.md) · [版本与下载](RELEASES.md) · [WhateverXe 补丁](../../patches/whateverxe/whateverxe-sv1-v1.0.patch)

第一阶段实测为 macOS Tahoe 26.7.3（25G342）。测试机是无内屏的 CF-SV1 主板改装小主机，i5-1135G7、16 GB LPDDR4X-4267、Iris Xe G7 80 EU（8086:9a49）。XCPM 变频正常，核显动态显存 1536 MB。下一阶段研究 Intel 宿主运行 ARM macOS 27，尚无本机验证结果。

## 选显示接口

两条路径分别验证了 1920×1200 @ 59 Hz、RGB 4:4:4 和 Metal 2。实测组合为 OpenCore 1.0.8、Lilu 1.7.2、WhateverXe 0.8.5 加本机补丁、WhateverXe-Graphics 0.4.5。

- [Type-C 模板](efi/v0.9-template/config.plist) 走 DDI3 DP Alt Mode，支持热插拔。两通道 HBR 重启曾约半数掉链。按 GOP 参数修复四个 DKL PLL 寄存器后，连续三次软重启均正常。无内屏时用 `-sv1-no-edp` 跳过不存在的 DDI0 AUX 探测，省去约 630 次超时，启动从 38 秒缩至 16 秒。有内屏机型不要套用。
- [HDMI 模板](efi/v1.0-template/config.plist) 保留 Type-C，增加 `-sv1-ddi5-hdmi`。板载 HDMI 走 DDI5/TC3，VBT 0x60d2。驱动经 GMBUS pin 11 读取 256 字节 EDID，启用 DKL PHY 与 TMDS，整理 EDID 为 RGB 输出。v1.0.2 处理重启时的 FIA 资源释放。冷启动接管 GOP 时若未触发 LightUpTMDS，实测用一次熄屏唤醒将亮屏时间从 58.7 秒缩至 25.2 秒。

**关机限制**　只接 HDMI 时，直接进入 S5 曾导致松下 EC 锁死。日常使用熄屏待机，关机前先断开 HDMI。熄屏后可快速恢复且网络保持连接。FACP bit 21 为 1，DSDT 缺少 `_S3`。注入 SSDT-S3 后唤醒报 EFI 0x1f，故关闭系统睡眠。FairPlay 流媒体 DRM 仍不可用。

## 准备本地 EFI

1. 保留可启动的原 EFI 和恢复介质。先在本地副本准备 OpenCore 1.0.8，选用一个模板。用 GenSMBIOS 为 MacBookPro16,2 生成独立的序列号、MLB 和 UUID，加上本机 6 字节 ROM，替换 `PlatformInfo → Generic` 中的四项占位值。
2. 用 iasl 编译对应的 [Type-C ACPI](efi/v0.9-template/ACPI/) 或 [HDMI ACPI](efi/v1.0-template/ACPI/) 中四份 DSL，按 `ACPI → Add` 放入 `EFI/OC/ACPI`。按 `Kernel → Add` 顺序补齐可用驱动，Lilu 在前。**WhateverGreen 与 WhateverXe 禁止同时启用。**
3. 检查引导参数、机型和固件。模板使用 Comet Lake CPUID、`AAPL,GfxYTile`、`framebuffer-stolenmem` 和 `-igfxdvmt`（60 MB DVMT）。松下 Aptio V 的 LoadImage 会影响 GetMemoryMap，模板启用了 DisableSecurityPolicy 与 ProtectUefiServices。模板关闭 SecureBootModel，并调整 SIP。用对应版本的 ocvalidate 检查副本后再测试。

## 外设与资料

- AX201 Wi-Fi 用 AirportItlwm-Tahoe v2.4.0-alpha，蓝牙（8087:0026）用 IntelBTPatcher 2.5.0、IntelBluetoothFirmware 2.4.0、BlueToolFixup 2.7.2。I219-V 用 IntelMausi 1.0.8。
- ALC295（8086:a0c8）通过 VoodooHDA_BL 3.7.1 验证了 3.5 mm 耳机和麦克风。Lexar 500 GB NVMe 已启用 TRIM，NVMeFix 曾引发内核崩溃，已禁用。
- 驱动记录 [HBR PLL](docs/upstream/pr-01-tgl-dkl-pll-hbr-4reg.md) · [DDI0 AUX](docs/upstream/pr-02-tgl-ddi0-aux-fast-fail.md) · [HDMI 修复前的端口分析](docs/upstream/issue-03-sv1-ddi5-tc3-hdmi.md)。
- [蓝牙构建工具](scripts/build-intelbtpatcher.py) 需自备 IntelBluetoothFirmware 源码、MacKernelSDK、Lilu SDK 和 Xcode 命令行工具。[松下 IFR 提取工具](scripts/extract-panasonic-bios-ifr.py) 需官方 BIOS 更新包、bsdtar 和 IFRExtractor-RS，离线分析固件。两者均可用 `--help` 查看参数。[亮屏服务历史脚本](scripts/install-hdmi-boot-kick.sh.txt) 仅供阅读，原逻辑会修改系统服务并触发显示器休眠。
- 旧配置供比较 [v0.6 Type-C](efi/v0.6-typec-working/config.plist) · [v0.7 蓝牙与音频](efi/v0.7-full-bt-audio/config.plist) · [v0.8 PLL 修复](efi/v0.8-dklpll-fixed/config.plist) · [v0.9 Wi-Fi 与快速启动](efi/v0.9-native-wifi-fastboot/config.plist)。
