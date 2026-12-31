# CF-SV9 · EFI

[中文](README.md) · [English](README.en.md) · [SHA256SUMS.txt](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/SHA256SUMS.txt)

按系统版本选包。Sonoma 包对应 AirportItlwm 2.3.0，Sequoia 包对应 2.4.0。两者都不是 Tahoe 验证包。

Choose by OS. Sonoma uses AirportItlwm 2.3.0 and Sequoia uses 2.4.0. Neither package has been validated on Tahoe.

**历史版本**　v1.6.1 记录 HDMI 音频、内置 Intel SST 麦克风与圆形触控板。v1.6.2 补充了 USB-C 和 HDMI 转换桥唤醒恢复。两个版本都没有独立的下载附件。v1.7.0 的说明含 Sequoia 睡眠观察，旧附件对应 Sonoma，两份资料分别保留。

### Sequoia 15.6

[下载 MacField-SV9-Sequoia-15.6.zip](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/MacField-SV9-Sequoia-15.6.zip) · [config.plist](efi/EFI/OC/config.plist)

SHA-256 `3a0cd8beee7e526c3787d3c476569b4db8146da7530b4f55cb9f41d9c69e0168`

### Sonoma 14.7.7 · v1.7.0

[下载 MacField-SV9-Sonoma-14.7.7-v1.7.0.zip](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/MacField-SV9-Sonoma-14.7.7-v1.7.0.zip) · [config.plist](efi/sonoma-14.7.7/EFI/OC/config.plist)

SHA-256 `27d4e8255d4bc93d3a79f6d03e2ff5d948bc22da1808b7e28bcb932325f611de`

## 使用前 / Before use

下载所选 ZIP 和校验文件，在同一目录运行 `shasum -a 256 <文件名>`，与上面的完整摘要核对。仓库目录仅保留配置和 ACPI。压缩包另含启动文件与驱动。已统一清空序列号、MLB、SystemUUID 和 ROM，补入许可说明，摘要已更新。请先备份可启动的 EFI，在副本中填入自己的身份信息。这次只验证了文件结构和引用，没有启动实测。

Compare the ZIP digest with the value above. The checkout contains the configuration and ACPI. Downloads include boot files and drivers. Identity fields are placeholders. Back up your working EFI and prepare a separate copy with your own values. The repacked files passed offline checks only.
