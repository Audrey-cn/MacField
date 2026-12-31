<p align="center">
  <img src="docs/media/hero-zh.png" width="100%" alt="MacField · XeControl 与 Intel 平台的 macOS 硬件诊断和兼容手册">
</p>

<p align="center">
  <a href="README.en.md">English</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1"><b>下载 XeControl Beta 1</b></a>　 ·　 <a href="tools/XeControl/BETA.md">测试指南</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231"><b>下载 EFI</b></a>　 ·　 <a href="docs/CASES.md">实测机型</a>　 ·　 <a href="docs/TROUBLESHOOTING-PLAYBOOK.md">排查故障</a>
</p>

## 黑苹果进了桌面，接下来呢？

**24 个核心怎么分工？两张显卡能不能各带一块 HiDPI 屏？旁边的 Mac 能不能直接借来当副屏？**

我们在 i9-13900 上边打字边记录 32 个逻辑核的活动，给核显和独显各接一块屏，轮流切分辨率。又让松下 SV9 和 M1 Max 互相做副屏，量了画面延迟和音画偏差。

**MacField** 收录让这些硬件在 macOS 上工作的驱动补丁、EFI 和排障方法。**[XeControl](tools/XeControl/)** 是每天用的 Mac 应用，负责看读数、调屏幕和连接附近的 Mac。Intel 和 Apple 芯片都有安装包，现有功能免费。安装应用不会替你改 EFI 或安装驱动。

[原生体验](#mac)　·　[大小核、功耗与共享显存](#silicon)　·　[局域网投屏与延迟](#sharing)　·　[逐屏调节](#screens)　·　[EFI 排障](#repair)

[![i9-13900 在 45、105、165 W 上限下实测 44.95、99.67、100.23 W。32 GiB 内存中，UHD 770 共享预算为 11.5 GiB。](docs/media/readings-zh.png)](docs/HFI-REVIEW.md#power)

<a id="mac"></a>

## 在黑苹果上找回的原生体验

| 日常使用 | 要解决的问题 | 实机结果 |
| --- | --- | --- |
| **两块屏同时开 HiDPI** | Z690 的副屏起初有 56 个模式，没有一个支持 2×。 | 按型号补齐系统模式后，主屏 **2560×1440**、副屏 **1920×1200** 同时开 2×。轮流切档，另一屏保持原档。退出后仍生效。[逐屏实测](docs/XE-DISPLAY-MODES.md#dual) |
| **核显、独显都能接显示器** | 换到主板 HDMI 后，桌面全是条纹，鼠标却清清楚楚。 | 顺着这个差异追到核显读错了图像排布。修正后，主板和 RX 5700 XT 两边换接都能清晰出画。[故障定位](docs/DUAL-GPU.md) |
| **把旧笔记本改成小主机** | 去掉内屏的 SV1 每次启动，还在等那块已经不存在的屏幕回应。 | 只在无内屏主板上跳过约 630 次超时，Type-C 接屏启动从 **38 秒缩到 16 秒**。Type-C、HDMI 分别跑通 1920×1200。[SV1 改装与关机限制](machines/cf-sv1-tgl/) |
| **一套键鼠跨两台电脑** | 想把指针从台式机的双屏移到 M1 Max，继续操作它自己的桌面。 | 13900 与 M1 Max 实测可用，掉线后也观察到系统重新连接。这是 macOS 自带的[通用控制](https://support.apple.com/zh-cn/102459)，和下方投屏可以同时使用。[现场记录](docs/CASES.md#continuity) |
| **合盖带走，开盖继续用** | SV9 有时只熄屏，内置麦克风也曾出现在列表里却收不到声音。 | 一次完整睡眠中，14 小时掉电 **4.1%**，开盖 **2.47 秒**唤醒。另一次唤醒后对着内置麦说话，输入电平随之跳动。同网同账号隔空投送也已跑通。[SV9 实测与限制](machines/cf-sv9-icl/) |

## 系统设置之外，能多控制什么？

<a id="silicon"></a>

### 01　给 i9 设功耗上限，给核显算共享内存预算

[macOS 电量模式](https://support.apple.com/zh-cn/101613)让受支持的 Mac 在功耗和性能之间取舍。在配有对应驱动的 Z690 上，XeControl 还能**直接设定瓦数，再读回 CPU 实际功率**。

**为什么设到 165 W，实测只有 100 W？** 上限给处理器留出余量。这组 32 线程负载从 105 W 档换到 165 W 档，实测功率只增加了 0.56 W。换到 45 W「安静」档，同一负载下读到 **44.95 W**。[测试方法与功耗控制](docs/HFI-REVIEW.md#power)

**8 个大核、16 个小核怎么分工？** 驱动根据线程优先级和硬件反馈，把合适的任务优先交给空闲的大核或小核。实机键盘输入期间，大核忙碌率 **62.4%**，小核 **0.53%**。这是整机活动采样，性能收益还需同条件对照。[调度逻辑与实测](docs/HFI-REVIEW.md)

**显存能从内存里借多少？** 这台机器装了 32 GiB 内存，UHD 770 的共享预算和 Metal 建议工作集都读到 **11.5 GiB**。核显按需借用内存，独显的显存单独计算。另一次离屏实验里，两个进程交接了 **43,200 帧**，最后 10,800 帧里，两边的 Metal 分配量净增均为 **0 B**。[预算算法与回收实验](docs/VRAM-PRESSURE.md)

> **实验室里还跑过 Blender。** UHD 770 已经能显示桌面，Blender 4.2.5 却在编译材质时卡住。定位到纹理原子操作后，专用适配让 EEVEE Next 改走内置的缓冲区路径。测试场景的 **59 条计算管线和 11 条渲染管线**全部编译通过，最终输出了图片。这项实验独立于 XeControl Beta。[实验范围](docs/CASES.md#blender)

<a id="sharing"></a>

### 02　借旁边的 Mac 做副屏，各自用自己的 Apple 账户

两端打开 **XeControl → 多端互联**，在可信局域网内直接邀请。对方接受后才传画面，无需登录同一个 Apple 账户。选「镜像」，可以只给对方看一个窗口、一块区域或整个主屏。选「扩展」，就能把自己的窗口拖到对方屏幕上。

![XeControl 多端互联，MacBook Air、Mac mini 和 HDMI 外屏并排显示，外屏处于扩展模式](docs/media/connectivity-zh.png)

<p align="center"><sub>原生界面 · 示例设备　　直连的 HDMI 外屏也有自己的卡片，右上角统一选择声音输出。</sub></p>

[苹果的隔空播放](https://support.apple.com/zh-cn/108046)也能允许同一网络上的其他人连接。XeControl 把下面几件事放进了同一次邀请和共享流程。

- **临时演示**　只分享选中的窗口，关窗就结束。接收方可以切到画中画，也能四指滑动，在全屏投影和自己的桌面间切换。
- **两块屏比例不同**　可以拉伸铺满，画面四边保留完整。
- **声音从哪里出**　支持传声时，可选本机、接收端或两端播放。选区内的通知也会入画，单窗口和选区共享时声音留在本机。
- **无线网络变慢**　发送端优先保留最新的待编码画面，持续拥堵时把帧率上限从 60 降到 30、20，缓解后逐级恢复，减少旧画面排队。[调节逻辑](tools/XeControl/LanVideoPacing.swift)

<details>
<summary>实测延迟有多大？展开看 SV9 与 M1 Max 双向数据</summary>

| 实测项目 | 方向 | 中位数 | 95% 的样本不超过 |
| --- | --- | ---: | ---: |
| 扩展桌面，采集到接收端入队 | SV9 → M1 Max | 56.42 ms | 185.54 ms |
| 声音与画面的时间差 | SV9 → M1 Max | 10.78 ms | 18.06 ms |
| 声音与画面的时间差 | M1 Max → SV9 | 13.46 ms | 27.96 ms |

第一行来自 623 秒的真实桌面扩展。后两行来自另一轮同步测试，每个方向各配对 30 次。以上均为软件计时，尚未测量从操作到屏幕实际发光的总延迟。不同账户的双机现场验证仍欢迎补充。[测试版本、复测差异与限制](docs/CASES.md#lan)

</details>

> **Z690 用户请留意**　UHD 770 在一次调试版发送测试中出现 GPU 重置。该机已暂停发送，保留接收。请勿尝试复现。[现场记录](docs/CASES.md#z690-hold)

<a id="screens"></a>

### 03　同一块外屏，两次暗得看不清，原因完全不同

在 13900 上，背光已经 **100%**，但显示器对比度是 **0**。只把对比度调到 50，画面就亮了。换到 M1 Max 的 USB-C，另一次调暗来自软件，RGB 曲线把白色输出压到了 **9.77%**。复现实验中，XeControl 约 6 秒就把外屏白色输出恢复到 100%，内屏保持原样。[两次暗屏的排查过程](docs/XE-DISPLAY-MODES.md#dim)

[![XeControl 图形与显示页，内外屏独立的分辨率、HiDPI、刷新率和亮度](docs/media/graphics-zh.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>XeControl 原生界面 · 示例设备与场景　　<a href="docs/media/overview-zh.png">查看本机概览</a>　　<a href="docs/XE-DISPLAY-MODES.md">逐屏管理指南</a></sub></p>

[系统显示器设置](https://support.apple.com/zh-cn/guide/mac-help/mh40768/mac)可以调整排列、镜像和分辨率。在 XeControl 里，亮度快捷键还可以跟着[鼠标或前台窗口](tools/XeControl/DisplayHotKeys.swift)走。换到另一张桌子，可以一次预览保存好的屏幕排列和模式，15 秒内不确认就自动还原。

<details>
<summary>展开查看办公桌与阅读场景</summary>

![XeControl 宽屏布局，左侧显示器设置与右侧场景预览](docs/media/scenes-zh.png)

[场景保存与恢复逻辑](tools/XeControl/DisplayScenes.swift)

</details>

<a id="repair"></a>

### 04　更新 EFI 后，有个设备不见了

在 SV9 上，同一版本号的两份麦克风驱动，只有一份能收音。用 XeControl 对比两份 EFI，再用 MacField 核对报告里实际加载的驱动，就能缩小排查范围。若结果和磁盘上的文件对不上，还要确认机器从哪份 EFI 启动。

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

## 菜单栏里的实时变化

<p align="center">
  <img src="docs/media/metrics-zh.gif" width="48%" alt="原生菜单面板演示，CPU、GPU、内存和上下行网速随样本更新">
  &nbsp;
  <img src="docs/media/status-zh.gif" width="48%" alt="交叉滑轨图标在日常、收到投屏邀请、暂停、记录与屏幕常亮五种状态间切换">
</p>

左侧用示例数据演示原生性能面板最近 60 秒的变化。右侧把同一枚菜单栏图标的五种状态放在一起对比，右上角的滑钮会随邀请、暂停、记录和常亮状态变化。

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

如果你有第 12 或 14 代 Intel 机器、扩展坞，或两台使用不同 Apple 账户的 Mac，一条日常使用记录就能补上我们缺的实测。欢迎通过 Issue 或 PR 提交机型、系统版本、接法和结果。现有功能全部免费，无需激活。独立实测也能计入[贡献记录](CONTRIBUTING.md)。
