# 松下 Let's Note CF-SV9 · Comet Lake-U

[简体中文](README.md) · [English](README.en.md)

MacField 第一阶段以 macOS 26 Tahoe 为目标。CF-SV9 的启动和外设兼容性仍待 Tahoe 实机验证。以下记录来自 macOS 14.7.7 Sonoma 和 15.6 Sequoia。目录沿用旧名，i5-10310U 属于 Comet Lake-U。

[恢复指南](docs/recovery.md) · [工程笔记](docs/engineering-notes.md) · [研究资料](research/README.md) · [版本记录](RELEASES.md) · [OpenCore 配置](efi/EFI/OC/config.plist)

## 实测机型

| 模块 | 规格 | 硬件 ID / 备注 |
| :--- | :--- | :--- |
| **机型 / BIOS** | Panasonic Let's Note `CF-SV9` (`CFSV9-2`) | BIOS `V2.00L16` |
| **处理器** | Intel Core i5-10310U | 10 代 Comet Lake-U（4 核 8 线程） |
| **核显 / 屏幕** | Intel UHD Graphics · 12.1" 1920×1200 (16:10) eDP | `8086:9b41` |
| **内存 / 存储** | 16 GB 板载内存 · 512 GB M.2 SATA SSD | — |
| **声卡 / 内置麦** | Realtek ALC295 + Intel cAVS 1.8 SST DMIC | `0x10f78369` / `8086:02c8` |
| **无线 / 蓝牙** | Intel Wi-Fi 6 AX201 (CNVio2) | `8086:02f0` |
| **有线网卡** | Intel Ethernet Connection I219-LM | `8086:0d4e` |
| **圆形触摸板** | Synaptics TM3562-003 (I2C-HID / RMI4) | `06CB:CDEA`（`UsagePage 0xFF00`） |
| **Type-C / 雷电 3** | Intel JHL7540 Titan Ridge | `8086:15e7 / 15e8 / 15e9` |
| **SD 读卡器** | O2 Micro OZ777 | `1217:8520` |

## 历史实测

- Sonoma 使用 AirportItlwm 2.3.0。后期 Sequoia 15.6 使用 AirportItlwm 2.4.0，SIP 开启。IntelMausi 1.0.8 注册了有线网卡，蓝牙已开启。同网同账号可隔空投送，离线互传待测。
- 物理核显为 `8086:9b41`，Sequoia 报告 `0x3ea5`，CFL 帧缓冲和 KBL 图形驱动均为 23.0.7。Metal 3 渲染读回 16 个像素均正确。内屏切到 1680×1050 后超时还原。Type-C DP 使用 `igfxonln=1 igfxagdc=0`，HDMI 冷启动花屏时可在唤醒后重插。
- AppleALC 1.9.8 布局 28 驱动扬声器。基于 `552b9a8` 编译的 IntelSSTDMIC 恢复了内置麦收音。后期 Sequoia 复测中，唤醒后电平随说话变化，期间有一路输入短暂消失。仅看版本号无法区分自编译版本和静音的 1.0.4 发布版。
- 圆形触控板使用 VoodooI2C 2.9.1 与 VoodooRMI 1.4.3。[日文键盘配置](extras/karabiner.json) 映射 F1–F3 到亮度与调度中心，Fn+F4–F6 由硬件处理音量键。
- 15.6 的 S3 合盖测试记录了 2.47 秒开盖唤醒和 14 小时掉电 4.1%。后续也出现过仅熄屏的情况，请结合电源灯和风扇判断睡眠状态。
- USB 外设与摄像头可用。AppleSDXC 已加载，实卡读写、雷电 PCIe 隧道和 VGA 待测。

[LICENSE](licenses/sv9/LICENSE) · [LICENSE-MITNC](licenses/sv9/LICENSE-MITNC) · [LICENSES.md](licenses/sv9/LICENSES.md)

## 🙏 致谢上游项目

- [Acidanthera](https://github.com/acidanthera) — `OpenCorePkg`、`Lilu`、`VirtualSMC`、`WhateverGreen`、`AppleALC`、`IntelMausi`、`VoodooPS2`、`VoodooInput`
- [qqaoshi888/IntelSSTDMIC](https://github.com/qqaoshi888/IntelSSTDMIC) — 让 Intel cAVS SST 内置阵列麦克风在 macOS 成为现实的核心驱动
- [VoodooI2C](https://github.com/VoodooI2C/VoodooI2C) & [VoodooRMI](https://github.com/VoodooSMBus/VoodooRMI) — 松下圆形 RMI4 触摸板的底层支持
- [OpenIntelWireless](https://github.com/OpenIntelWireless) — `AirportItlwm` & `IntelBluetoothFirmware`
- [1Revenger1/ECEnabler](https://github.com/1Revenger1/ECEnabler) & [USBToolBox](https://github.com/USBToolBox)
- [pqrs-org/Karabiner-Elements](https://github.com/pqrs-org/Karabiner-Elements)
