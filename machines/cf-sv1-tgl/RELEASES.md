# CF-SV1 · EFI

[中文](README.md) · [English](README.en.md) · [SHA256SUMS.txt](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/SHA256SUMS.txt)

按显示接口选包。历史 v1.0.2 发布说明列出 i5-1145G7，工程实测记录为无内屏 i5-1135G7。两者不可混作同一台机器。HDMI 版启用 `-sv1-ddi5-hdmi`。带内屏机型先核对 eDP 相关参数。仅接 HDMI 关机有风险。

Choose by connector. The original v1.0.2 notes name an i5-1145G7. Our measured board had an i5-1135G7 and no internal panel. Check eDP options first on a laptop. HDMI-only shutdown may lock the controller.

迁移包移除个人签名关联的 AMFIAnchor 与 AMFIAnchorInjector，并停用对应项。依赖原签名环境的功能需另行核实。

The two personal trust-anchor extensions are omitted and disabled. Features that depended on the original signing environment remain unverified.

### HDMI · v1.0.2

[下载 MacField-SV1-v1.0.2-HDMI.zip](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/MacField-SV1-v1.0.2-HDMI.zip) · [config.plist](efi/v1.0.2-hdmi/EFI/OC/config.plist)

SHA-256 `38bd3625876089eeaab4f08a769e670493028b40b4ce386772f18f4cc0013752`

### Type-C Daily · v1.0.2

[下载 MacField-SV1-v1.0.2-TypeC-Daily.zip](https://github.com/Audrey-cn/MacField/releases/download/efi-20261231/MacField-SV1-v1.0.2-TypeC-Daily.zip) · [config.plist](efi/v1.0.2-typec-daily/EFI/OC/config.plist)

SHA-256 `ba97e98830cd63177a24afa85342d7781bc9435ba5196ec194a7bba318c02468`

## 使用前 / Before use

下载所选 ZIP 和校验文件，在同一目录运行 `shasum -a 256 <文件名>`，与上面的完整摘要核对。仓库目录仅保留配置和 ACPI。压缩包另含启动文件与驱动。已统一清空序列号、MLB、SystemUUID 和 ROM，补入许可说明，摘要已更新。请先备份可启动的 EFI，在副本中填入自己的身份信息。这次只验证了文件结构和引用，没有启动实测。

Compare the ZIP digest with the value above. The checkout contains the configuration and ACPI. Downloads include boot files and drivers. Identity fields are placeholders. Back up your working EFI and prepare a separate copy with your own values. The repacked files passed offline checks only.
