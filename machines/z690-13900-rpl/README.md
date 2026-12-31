# ASRock Z690-C/ac · i9-13900

[English](README.en.md) · [OpenCore 配置](efi/EFI/OC/config.plist) · [WhateverXe 补丁](../../patches/whateverxe/README.md)

这份脱敏模板供离线核对。请在仓外副本中补齐驱动和自己的身份信息，保留可启动的 EFI 备份。实测使用 macOS Tahoe 26.7.3（25G342，Darwin 25.6.0）、32 GiB DDR4 和 Intel AX210。下列记录来自当时的实机环境，公开副本只做了离线检查。

## 显示与兼容性

- 早期 UHD 770（8086:a780）搭配 RX 6500 XT（1002:743f），两次启动均识别双卡。主板 HDMI 预接并重启后桌面正常。AMD 侧仅观察到 IONDRVFramebuffer，独显加速尚未验证。
- 2026 年 12 月 31 日的组合为 UHD 770 与 RX 5700 XT 8 GB（1002:731f）。主板 HDMI 为主屏，1920 × 1080、60 Hz。两卡均报告 Metal 3，分别匹配 IntelAccelerator 与 AMDNavi10。核显共享预算 11776 MiB，独显报告 8176 MiB。枚举阶段未执行双卡渲染或编码。
- 12 月 29 日的 HDMI 双向改接测试发现核显接管时扫描面误用 Tile-X。给 `PciRoot(0x0)/Pci(0x2,0x0)` 设置 `AAPL,GfxYTile` 数据 `01000000` 后转为 Tile-Y，两向画面清晰，GPU 重启报告无新增。模板已含此项。
- 实测双卡还使用 `Booter.Quirks.ResizeAppleGpuBars=0` 和 AMD 端点的 `AAPL,aux-power-connected` 数据 `01000000`。模板保留原值 `-1`，未写 AMD 属性。启用 8 GB ReBAR 时，若 BAR0 丢失或卡在苹果标志，请先核对 PCI 路径和固件，再在私有副本中对照上述设置。
- [UHD 770 历史实测](../../tools/Metal3Bridge/)覆盖 Blender 4.2.5、Godot 4.3、Qwen 推理、Chrome WebGL2/WebGPU 和本地 AVPlayer 播放。部分图形测试依赖额外的 Metal3Bridge。Safari 图形、长期运行、连续睡醒及跨显卡自动切换仍待验证。媒体硬件实验暂停。

## 私有副本

1. 采用同版本 OpenCorePkg 的 BOOTx64.efi、OpenCore.efi 和配置列出的 UEFI 驱动。公开副本使用内置选择器，移除了额外启动项和工具。为 MacPro7,1 填入自己的 SystemSerialNumber、MLB、SystemUUID 和 ROM。模板保留了降低系统保护的 CSR 设置及关闭的 SecureBootModel，先评估风险。
2. 按 Kernel/Add 补齐本地扩展。Lilu 必须先于 WhateverXe，勿同时启用 WhateverGreen 或 CpuTopologyRebuild。私有签名配置及 AMFIAnchor 两项已移除或停用。使用自己的受信任配置。Wi-Fi 和蓝牙扩展的 Tahoe 注释指向 25G450，需另核对 25G342 兼容性。模板使用 `alcid=11`，前置耳机和麦克风的实测值为 12。
3. [ACPI 表](efi/EFI/OC/ACPI/)包含 AWAC、EC/USBX、PLUG、唤醒修正和 [XHCI 睡眠源码](acpi-src/SSDT-XHCI-S3D.dsl)。先核对本机 DSDT 路径和两项 _PRW 补丁。PEG0 NVMe 屏蔽表默认禁用，已去掉对应的类别覆盖。用匹配版本的 ocvalidate 检查本地副本，再从独立介质试启动。

## 本地编译

在本目录执行。使用 Xcode、Python 3 和包含[清单](../../patches/whateverxe/z690.json)所列提交的本地 WhateverXe、MacKernelSDK、Lilu 克隆。固件目录由用户合法提供 tgl_huc.bin 和 tgl_guc_70.bin。输出目录须是 Git 工作树之外尚不存在的私有路径。

```sh
python3 -B scripts/verify-z690.py
python3 -B scripts/build-z690.py --whateverxe "$WEX_REPO" --sdk "$MACKERNELSDK_REPO" \
  --lilu "$LILU_REPO" --firmware "$FIRMWARE_DIR" --out "$PRIVATE_BUILD"
python3 -B scripts/verify-z690.py --kext "$PRIVATE_BUILD/source/build/WhateverXe.kext"
```

脚本只使用 reference 补丁和四个配套头文件。首项检查源文件摘要、加载顺序和启动参数，末项检查本地驱动与参考构建的一致性，允许 LC_UUID 变化。固件、生成头、编译结果、私有签名材料和原始现场记录均留在本地。
