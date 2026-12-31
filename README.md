<img src="tools/XeControl/Artwork/XeControl-A3.png" width="86" align="right" alt="XeControl">

# MacField

**从一份本机体检，到一次能复现的硬件修复。**

[English](README.en.md) · [实测机型](docs/CASES.md) · [排障手册](docs/TROUBLESHOOTING-PLAYBOOK.md) · [EFI 下载](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231) · [参与验证](CONTRIBUTING.md)

遇到黑屏、睡醒后外设消失，或换了 EFI 却不知道哪个驱动生效，可以从这里开始。**XeControl** 在 Mac 上采集状态和管理硬件。**MacField** 用本地报告、EFI 副本和实机记录，帮助你决定先查哪一步、如何验证和何时回退。

当前主线是 Intel 上的 **macOS 26 Tahoe**。macOS 15 仅作历史对照。下一阶段研究在 Intel 宿主上运行 ARM 版 macOS 27，[完整桌面仍待验证](TODO.md)。

## 从你的情况开始

| 当前情况 | 下一步 |
| --- | --- |
| 进不了桌面 | 在另一台有 Python 3 的机器上运行下方第二条命令。按[最后可见画面](docs/TROUBLESHOOTING-PLAYBOOK.md)缩小范围。 |
| 能登录，硬件表现异常 | [本地构建 XeControl](tools/XeControl/README.md)，导出精简诊断报告。对比故障前后同一台机器的状态。 |
| 准备改引导 | 先做[可验证的备份](docs/EFI-ROLLBACK.md)，再检查副本里的驱动、版本、ACPI 和 USB 映射。 |
| 想复现实验 | 从[复现指南](docs/REPRODUCE-FROM-SCRATCH.md)开始，记录系统构建号、显卡、接线和回退结果。 |

在仓库根目录运行，前两条无需本机报告。第三条请替换成自己的文件路径。

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
python3 -B scripts/macfield.py --report report.zip --efi ./backup/EFI
```

诊断脚本只读本地文件。仓库里的模板可用于对照。要检查文件是否齐全，请明确传入完整的 EFI 副本。模式匹配无法证明本次实际从哪个分区启动。

## 硬件资料

| 机型 | 已有证据和已知限制 | 入口 |
| --- | --- | --- |
| Panasonic CF-SV1 · Tiger Lake | 无内屏改装机，Type-C 和 HDMI 分别调通。仅接 HDMI 时有关机风险。 | [指南](machines/cf-sv1-tgl/) · [两种 EFI](machines/cf-sv1-tgl/RELEASES.md) |
| Panasonic CF-SV9 · Comet Lake-U | Sonoma 与 Sequoia 两个版本。睡眠、数字麦克风和触控板有实测，HiDPI 闪烁待定位。 | [指南](machines/cf-sv9-icl/) · [两种 EFI](machines/cf-sv9-icl/RELEASES.md) |
| Z690 · i9-13900 · UHD 770 | 分开记录 RX 5700 XT 和 RX 6500 XT。提供源码、补丁和配置模板，媒体与投屏重置路径停测。 | [指南](machines/z690-13900-rpl/) · [驱动补丁](patches/whateverxe/) |

所有 EFI 均移除设备身份。请先核对机型和面板，保留已知可启动的救援介质。不要直接覆盖正在使用的 EFI。

## 一起验证

[提交脱敏案例](https://github.com/Audrey-cn/MacField/issues/new/choose) · [待验证项目](TODO.md) · [许可与上游](THIRD_PARTY.md) · [维护者 Audrey-cn](https://github.com/Audrey-cn)

这里统一接收 SV1、SV9、Z690 和 XeControl 的 Issue 与 PR。当前公开功能无需激活。
