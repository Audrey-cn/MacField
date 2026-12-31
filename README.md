<p align="center">
  <img src="docs/media/hero-zh.png" width="100%" alt="MacField · XeControl 与 Intel 平台的 macOS 硬件诊断和兼容手册">
</p>

<p align="center">
  <a href="README.en.md">English</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1"><b>下载 XeControl Beta 1</b></a>　 ·　 <a href="tools/XeControl/BETA.md">测试指南</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231"><b>下载 EFI</b></a>　 ·　 <a href="docs/CASES.md">实测机型</a>　 ·　 <a href="docs/TROUBLESHOOTING-PLAYBOOK.md">排查故障</a>
</p>

**把另一台 Mac 当作第二块屏幕**<br>
在 **XeControl → 多端互联** 里，找到同一局域网的 Mac。选「镜像」共享窗口、区域或整个主屏幕，选「扩展」把窗口拖到另一台 Mac。对方接受邀请后才会显示画面。

![XeControl 多端互联，MacBook Air、Mac mini 和 HDMI 外屏并排显示，外屏处于扩展模式](docs/media/connectivity-zh.png)

<p align="center"><sub>原生界面 · 示例设备　　直连的 HDMI 外屏可在卡片上切换镜像和扩展，声音输出在右上角选择。</sub></p>

**合盖再打开，外屏变暗了。到底是亮度、色彩，还是系统没认出这块屏？**<br>
用 **XeControl** 查看每块屏幕的状态，用 **MacField** 对比变化，再按机型找到可验证的恢复步骤。

[![XeControl 图形与显示页，内外屏独立的分辨率、HiDPI、刷新率和亮度](docs/media/graphics-zh.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>XeControl 原生界面 · 示例设备与场景　　<a href="docs/media/overview-zh.png">查看本机概览</a>　　<a href="docs/XE-DISPLAY-MODES.md">逐屏管理指南</a></sub></p>

<details>
<summary>展开查看办公桌与阅读场景</summary>

![XeControl 宽屏布局，左侧显示器设置与右侧场景预览](docs/media/scenes-zh.png)

保存常用的屏幕排列和显示模式。切换时先预览，15 秒内没有确认就自动还原。

</details>

## 菜单栏里的实时变化

<p align="center">
  <img src="docs/media/metrics-zh.gif" width="48%" alt="原生菜单面板演示，CPU、GPU、内存和上下行网速随样本更新">
  &nbsp;
  <img src="docs/media/status-zh.gif" width="48%" alt="交叉滑轨图标在日常、收到投屏邀请、暂停、记录与屏幕常亮五种状态间切换">
</p>

左侧用示例数据演示原生性能面板最近 60 秒的变化。右侧把同一枚菜单栏图标的五种状态放在一起对比，右上角的滑钮会随邀请、暂停、记录和常亮状态变化。

## 选一条排查路径

| 你看到的现象 | 从哪里开始 |
| --- | --- |
| 黑屏，进不了桌面 | 在另一台有 Python 3 的电脑上，从[最后可见画面](docs/TROUBLESHOOTING-PLAYBOOK.md)开始定位。 |
| 睡醒后画面缩在左上角 | 先核对[整机唤醒记录](docs/WAKE-AUDIT.md)，对比桌面尺寸、渲染像素与实屏边缘。 |
| 更新 EFI 后外设消失 | [备份现有引导](docs/EFI-ROLLBACK.md)，在副本上检查驱动、ACPI 和 USB 映射，再核对[实际加载的版本](docs/EFI-MANAGER.md)。 |

在仓库根目录试一下。前两条无需连接故障机器，第三条请换成自己的报告和 EFI 路径。

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
python3 -B scripts/macfield.py --report report.zip --efi ./backup/EFI
```

<details>
<summary>没有诊断报告？用仓库里的 SV9 配置试一次</summary>

```sh
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0
```

输出中的 `template-identity` 表示配置仍含身份占位值。单个 plist 只能核对设置。传入完整的 EFI 副本后，工具才会检查关联文件是否齐全。两种检查都无法证明机器实际从哪个分区启动。

诊断脚本只读本地文件。对照故障前后和恢复后的三份报告，见[复现指南](docs/REPRODUCE-FROM-SCRATCH.md)和[排障手册](docs/TROUBLESHOOTING-PLAYBOOK.md)。

</details>

## 硬件资料

当前主线为 Intel 上的 **macOS 26 Tahoe**，macOS 15 仅作历史对照。下一阶段将研究在 Intel 宿主上运行 ARM 版 macOS 27，[完整桌面仍待验证](TODO.md)。

| 机型 | 已有证据和已知限制 | 入口 |
| --- | --- | --- |
| Panasonic CF-SV1 · Tiger Lake | 无内屏改装机，Type-C 和 HDMI 分别调通。仅接 HDMI 时有关机风险。 | [指南](machines/cf-sv1-tgl/) · [两种 EFI](machines/cf-sv1-tgl/RELEASES.md) |
| Panasonic CF-SV9 · Comet Lake-U | Sonoma 与 Sequoia 两个版本。睡眠、数字麦克风和触控板有实测，HiDPI 闪烁待定位。 | [指南](machines/cf-sv9-icl/) · [两种 EFI](machines/cf-sv9-icl/RELEASES.md) |
| Z690 · i9-13900 · UHD 770 | 分开记录 RX 5700 XT 和 RX 6500 XT。提供源码、补丁和配置模板，媒体与投屏重置路径停测。 | [指南](machines/z690-13900-rpl/) · [驱动补丁](patches/whateverxe/) |

所有 EFI 均移除设备身份。请先核对机型和面板，保留已知可启动的救援介质。不要直接覆盖正在使用的 EFI。

## 一起验证

[提交脱敏案例](https://github.com/Audrey-cn/MacField/issues/new/choose) · [待验证项目](TODO.md) · [许可与上游](THIRD_PARTY.md) · [维护者 Audrey-cn](https://github.com/Audrey-cn)

这里统一接收 SV1、SV9、Z690 和 XeControl 的 Issue 与 PR。现有功能全部免费，无需激活。独立实测也能计入[贡献记录](CONTRIBUTING.md)。
