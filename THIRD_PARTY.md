# 来源与许可 / Sources and licenses

MacField 自有代码和文档沿用根目录 [MIT 许可](LICENSE)，另有明确许可的部分依其原条款。第三方代码、驱动、固件和资源各自保留原许可和版权声明。

MacField’s original code and documentation retain the root [MIT license](LICENSE) where applicable. Separately licensed material and third-party code, drivers, firmware and assets retain their own terms and notices.

[CF-SV9 原许可清单](machines/cf-sv9-icl/licenses/sv9/LICENSES.md) 仅将列出的文件中可独立分离、由 Audrey-cn 持有权利的原创文字和代码纳入 MITNC-1.0。既有 MIT 授权继续有效。两个 SV9 发布包已统一身份占位值并补入许可声明，见 `NOTICE/sv9/`。

The [CF-SV9 license list](machines/cf-sv9-icl/licenses/sv9/LICENSES.md) limits MITNC-1.0 to separable original prose and code owned by Audrey-cn in the listed files. Prior MIT grants remain in force. Both SV9 archives use sanitized identity placeholders and include notices under `NOTICE/sv9/`.

## 图形工具 / Graphics tools

- [XePlay Compatibility](tools/XePlay/Compatibility/) · [LGPL-2.1-or-later](tools/XePlay/Compatibility/COPYING.LIB). [Wine 11.23](https://github.com/wine-mirror/wine/blob/wine-11.23/LICENSE) © 1993–2026 the Wine project authors. [DXMT v0.81](https://github.com/3Shain/dxmt/blob/v0.81/LICENSE) © 2023–2026 Feifan He for CodeWeavers. Source adaptations only. Supply the original sources and runtimes locally and retain their upstream notices.
- [Metal checks](tools/Metal3Bridge/Checks/), [DrawRange](tools/Metal3Bridge/DrawRange/) and [timing.mm](tools/Metal3Bridge/Readback/timing.mm) · [GPL-2.0-or-later](tools/Metal3Bridge/Checks/COPYING) as marked. The app-side Readback library is MIT.
- [游戏测量 / Game measurements](tools/XePlay/Measurements/) 使用 [C-SDL-Snake](https://github.com/nullstare/C-SDL-Snake) 与 [SDL](https://github.com/libsdl-org/SDL)。仅收录测量结果。No third-party game code, artwork or executables are distributed here.

## 驱动与启动组件 / Drivers and boot components

[源码与许可索引](machines/cf-sv9-icl/research/src/README.md) 记录 IntelSSTDMIC、itlwm、Lilu 和 MacKernelSDK 的源码快照、版本参考及许可。四个发布包均附 `NOTICE/IntelSSTDMIC/` 和 `NOTICE/itlwm/`，后者含 Wi-Fi 固件声明。源码树省略独立固件和私钥。

The [source and license index](machines/cf-sv9-icl/research/src/README.md) covers the IntelSSTDMIC, itlwm, Lilu and MacKernelSDK snapshots, version references and licenses. All four archives include `NOTICE/IntelSSTDMIC/` and `NOTICE/itlwm/`, including the Wi-Fi firmware notice. Standalone firmware and private keys are omitted from the source tree.

| 范围 / Scope | 上游项目 / Upstream projects |
| --- | --- |
| SV1 + SV9 | [OpenCorePkg](https://github.com/acidanthera/OpenCorePkg) · [OcBinaryData](https://github.com/acidanthera/OcBinaryData) · [Lilu](https://github.com/acidanthera/Lilu) · [VirtualSMC](https://github.com/acidanthera/VirtualSMC) · [IntelMausi](https://github.com/acidanthera/IntelMausi) · [BrcmPatchRAM](https://github.com/acidanthera/BrcmPatchRAM) (BlueToolFixup) · [IntelBluetoothFirmware](https://github.com/OpenIntelWireless/IntelBluetoothFirmware) · [itlwm](https://github.com/OpenIntelWireless/itlwm) (AirportItlwm) · [USBToolBox](https://github.com/USBToolBox/kext) |
| SV1 | [WhateverXe](https://github.com/b00t0x/WhateverXe) · [CPUFriend](https://github.com/acidanthera/CPUFriend) · [NVMeFix](https://github.com/acidanthera/NVMeFix) · [VoodooHDA](https://github.com/CloverHackyColor/VoodooHDA) (VoodooHDA_BL) |
| SV9 | [WhateverGreen](https://github.com/acidanthera/WhateverGreen) · [AppleALC](https://github.com/acidanthera/AppleALC) · [BrightnessKeys](https://github.com/acidanthera/BrightnessKeys) · [HibernationFixup](https://github.com/acidanthera/HibernationFixup) (Sequoia) · [ECEnabler](https://github.com/1Revenger1/ECEnabler) · [IntelSSTDMIC](https://github.com/qqaoshi888/IntelSSTDMIC) · [VoodooI2C](https://github.com/VoodooI2C/VoodooI2C) · [VoodooPS2](https://github.com/acidanthera/VoodooPS2) · [VoodooInput](https://github.com/acidanthera/VoodooInput) · [VoodooRMI](https://github.com/VoodooSMBus/VoodooRMI) · [VoodooSMBus](https://github.com/VoodooSMBus/VoodooSMBus) |

SV1 的 Type-C Daily 和 HDMI 公开包移除个性化的 AMFIAnchorInjector 与 AMFIAnchor，并停用对应配置项。

The public SV1 Type-C Daily and HDMI archives omit the personalized AMFIAnchorInjector and AMFIAnchor extensions and disable their configuration entries.
