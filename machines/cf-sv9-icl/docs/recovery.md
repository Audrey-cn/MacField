# CF-SV9 恢复指南 / Recovery

## 恢复启动

1. 备份数据、完整 ESP 和当前电源设置（`pmset -g custom`）。准备可独立启动的恢复介质。通过 `diskutil list` 确认目标磁盘及 EFI 分区。保留 Windows 和厂商目录。
2. 先从外置介质测试已知可用的 EFI。优先恢复自己的备份。使用[公开配置](../efi/EFI/OC/config.plist)时，先核对 [版本记录](../RELEASES.md) 和对应的驱动、ACPI 表及 OpenCore 版本。配置中的 `PlatformInfo → Generic` 需在本地填入自己的 MacBookPro16,3 标识。Windows 自定义启动项须先核对分区路径。
3. 用对应版本的 `ocvalidate` 检查配置。确认外置引导可用后，再将匹配的 `EFI/BOOT` 和 `EFI/OC` 放回目标 ESP。失败时用恢复介质启动，恢复原目录。
4. 旧版 Sonoma 14.7.7 使用 AirportItlwm 2.3.0。Sequoia 15.6 后期使用 2.4.0，早期恢复方案为 itlwm 2.3.0 配合 HeliPort。按实际驱动选择连接方式。
5. 需要恢复快捷键时，安装 Karabiner-Elements，在登录项启用后台服务并允许 `karabiner_grabber` 输入监控。[脚本](../extras/post-install.sh) 仅在显式选择时应用键位或历史 S3 设置。S3 设置会禁用休眠和网络保活，先核对[工程笔记](engineering-notes.md)中的固件条件。

## Boot recovery

1. Back up your data and entire ESP. Record `pmset -g custom` and prepare independent boot media. Check the target disk and EFI partition with `diskutil list`. Preserve Windows and vendor folders.
2. Test your known working EFI externally first. For the [public configuration](../efi/EFI/OC/config.plist), check the [release notes](../RELEASES.md) and match OpenCore, drivers and ACPI tables. Supply your own MacBookPro16,3 identifiers locally under `PlatformInfo → Generic`. Check the partition path before enabling a custom Windows entry.
3. Run the matching `ocvalidate`. Once external boot succeeds, restore the matching `EFI/BOOT` and `EFI/OC` to the target ESP. Roll back from the external media if needed.
4. Sonoma 14.7.7 used AirportItlwm 2.3.0. Later Sequoia 15.6 used 2.4.0. An earlier Sequoia recovery used itlwm 2.3.0 with HeliPort.
5. Install Karabiner-Elements, allow its background service and grant Input Monitoring to `karabiner_grabber`. Run the [script](../extras/post-install.sh) with `--keys` for the JIS profile. Use `--s3` only after checking the firmware conditions in the [engineering notes](engineering-notes.md). It disables hibernation and TCP keepalive.
