<p align="center">
  <img src="docs/media/hero-zh.png" width="100%" alt="MacField · Intel 平台的 macOS 硬件兼容与开发手册">
</p>

<p align="center">
  <a href="README.en.md">English</a>　 ·　 <a href="#start">从这里开始</a>　 ·　 <a href="#agent">交给 Agent</a>　 ·　 <a href="#work">技术突破</a>　 ·　 <a href="#metal3">Metal 3</a>　 ·　 <a href="#open">尚待攻克</a>　 ·　 <a href="#contribute">参与贡献</a>　 ·　 <a href="#tool">桌面辅助工具</a>
</p>

**MacField 是一个研究黑苹果硬件兼容性的开发仓库。** 我们在 Intel 电脑上运行 **macOS 26 Tahoe**，从 OpenCore 引导一路查到[Metal 3 图形加速与本地推理](#metal3)、大小核调度、功耗、内屏和睡眠唤醒。仓库按机型整理 EFI 配置、驱动补丁、失败现象和恢复方法。macOS 15 保留作历史对照。

你可以用它判断一台机器值不值得装，找出升级后哪一步出了问题，也可以把自己的硬件适配成果带回社区。**机器还进不了桌面也能用。** 查资料和检查 EFI 都不需要先装应用。

<a id="start"></a>

## 第一次来，从你手头的情况开始

| 目前到哪一步了 | 先做什么 | 入口 |
| --- | --- | --- |
| 还在选硬件 | 按 CPU、显卡、接口和系统构建号找相近样本。开机、加速、睡醒分开看。 | [实测矩阵](docs/CASES.md) · [从零开始](docs/REPRODUCE-FROM-SCRATCH.md) |
| 已有一份 EFI，准备试机 | 备份能启动的原件，确认救援盘可用。先在副本检查启动文件、驱动依赖、ACPI 和内核版本。 | [核对 EFI](docs/EFI-MANAGER.md) · [如何退回](docs/EFI-ROLLBACK.md) |
| 黑屏或卡在进度条 | 记下最后出现的画面、停留时间和上一次改动。可以在另一台电脑上查下一步。 | [按启动阶段排查](docs/TROUBLESHOOTING-PLAYBOOK.md) · [双显卡黑屏](docs/DUAL-GPU.md) |
| 已经能进桌面 | 逐项核对显示、输入、收音、联网和睡醒。一次只改一项，改完回到原场景复测。 | [显示模式](docs/XE-DISPLAY-MODES.md) · [唤醒记录](docs/WAKE-AUDIT.md) · [可选体检](#tool) |

**先试一次离线排查。** 下载并解压[仓库源码](https://github.com/Audrey-cn/MacField/archive/refs/heads/main.zip)，在包含 `scripts` 的目录里用 Python 3.9 或更高版本运行。第二条适用于已看到引导画面、系统接管显示时才黑屏的情况。

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
```

第一条列出每代 CPU 的实测和空缺。第二条会告诉你先看哪个接口、何时停手，以及怎样确认桌面真的恢复。没有看到 OpenCore 菜单时，改用 `--boot-stage picker`。[查看全部阶段和 EFI 示例](docs/REPRODUCE-FROM-SCRATCH.md)

<a id="agent"></a>

## 让 Agent 帮你查

把仓库目录交给 Agent，补上知道的硬件和现象。下面这段可以直接复制。

> 先读 [AGENTS.md](AGENTS.md)。我的机型或主板是〔填写〕，CPU 和显卡是〔填写〕，显示器接在〔接口〕，系统版本是〔填写〕。最近改了〔填写〕，现在停在〔最后画面或故障现象〕。请用 MacField 做只读排查，找最接近的实测案例，说明哪些条件对不上。给我一个能撤销的下一步、停止条件、恢复方法和验收标准。缺证据的地方标明未知。

<details>
<summary>Agent 如何读仓库、离线检查配置并返回依据</summary>

```sh
python3 -B scripts/macfield.py --matrix --json
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0 --json
```

这里用的是仓内 SV9 样例。结果中的 `template-identity` 表示身份仍为占位值，`bootSource=unverified` 表示启动分区尚未核实。单份配置只能查设置，传入完整 EFI 副本才能核对关联文件。

让 Agent 从 [machines/](machines/) 找机型，从 [patches/](patches/whateverxe/) 对照驱动改动，沿 [scripts/macfield.py](scripts/macfield.py) 返回的 `routes` 查验。保留原始报告和完整 EFI 在本机，公开反馈只用[脱敏摘要](CONTRIBUTING.md)。

</details>

<a id="work"></a>

## 我们把社区已有的工作往前推进了哪一步？

### 第 13 代桌面核显，跑到裸机双屏

[WhateverXe 上游](https://github.com/b00t0x/WhateverXe#tested-on-hardware)列有第 12 代桌面 UHD 770 的硬件测试。[社区的第 13 代案例](https://github.com/b00t0x/WhateverXe/issues/82)在虚拟机里直通显卡，原始报告把裸机启动列为未测。我们在 **Z690 + i9-13900 实体机** 上，把一块屏接主板 UHD 770，另一块接 RX 5700 XT，继续验证了以下问题。

| 实机遇到的事 | 怎么查，最后做到哪一步 |
| --- | --- |
| 桌面全是条纹，鼠标却很清楚 | 顺着这个差异查到核显用错了图像排布。修正后，主板和独显的 HDMI 双向换接都能清晰出画。[故障定位](docs/DUAL-GPU.md) |
| 副屏有 56 个分辨率模式，一个 2× 都没有 | 按型号补齐系统模式，主屏 **2560×1440**、副屏 **1920×1200** 同时开原生 2×。轮流切档，另一屏不跳，退出应用仍保持。[逐屏记录](docs/XE-DISPLAY-MODES.md#dual) |
| 台式机和 M1 Max 想共用一套键鼠 | 实测 macOS 原生[通用控制](https://support.apple.com/zh-cn/102459)可跨过台式机双屏，操作 M1 自己的桌面。两端还曾在另一条投屏会话中自行重连。[现场记录](docs/CASES.md#continuity) |

<a id="metal3"></a>

### UHD 770 的 Metal 3 能跑到哪一步？

**同一段着色器，在黑苹果和 M1 Max 上算出的结果一样吗？** 我们把同一份输入交给 M1 Max 原生 Metal 着色语言（MSL）3.2 和 UHD 770 上转换后的 MSL 3.0。第一次有 384 字节不同，全部来自分组求和。M1 每组有 32 路相加，Intel 这次只有 8 路。保留两边的原始结果，再让 M1 每组也只加 8 路，**5,920 / 5,920 字节完全一致**。[逐字节对照](tools/Metal3Bridge/README.md#native)

[![与 Intel 对照，M1 Max 原始结果相同 5,536 字节，统一为 8 路参与求和后相同 5,920 字节。](docs/media/shader-zh.png)](tools/Metal3Bridge/README.md#native)

| 实际负载 | 在 i9-13900 核显上做到了什么 |
| --- | --- |
| [Blender 4.2.5 · EEVEE Next](tools/Metal3Bridge/README.md#blender) | 解决材质编译失败，**70 条管线全部通过编译并成功出图**。逐次检查阴影计算，又发现 192 次调度缩小了线程组。修复后 192 次都按要求使用完整的 32×32 线程组。 |
| [Godot 4.3 · 3D 场景](tools/Metal3Bridge/README.md#apps) | 修复计算管线创建和 Metal 3.1 动态顶点步长问题。Mobile、Forward+ 都能渲染，分别重开两次，输出可逐字节复现。 |
| [llama.cpp · Qwen2.5 0.5B](#inference) | 核显接手了 **全部 25 层**。用独立浮点参考复核两条提示，生成的 token ID 分别匹配 **24/24、128/128**。默认 CPU 路径存在差异。 |

**渐变能加速，随机噪声也得跑得稳。** UHD 770 上，默认的 CCS 无损压缩策略适合渐变，遇到噪声却会拖慢复制。我们让 Metal3Bridge 在分配前抽样，按纹理选择策略。同批实测中，渐变比禁用 CCS 快 **54.6%**，噪声从默认的 **39.70** 回到 **41.42 GB/s**，与禁用 CCS 时的 **41.34 GB/s** 基本持平。仅测接入该策略的私有纹理复制。[实测方法与代码](tools/Metal3Bridge/README.md#textures) · [最初的回退记录](tools/Metal3Bridge/README.md#textures-before)

[![UHD 770 复制 4096×4096 私有纹理。按禁用 CCS、默认策略、逐纹理选择排列，渐变为 41.16、63.61、63.65 GB/s，噪声为 41.34、39.70、41.42 GB/s。](docs/media/texture-policy-zh.png)](tools/Metal3Bridge/evidence/texture-policy.csv)

<a id="inference"></a>

### 在 Intel 黑苹果上跑本地模型，核显和 CPU 谁快？

在这台机器上，**生成文本时 CPU 更快**。两次均使用 Qwen2.5-0.5B-Instruct Q4_K_M 和 8 个 CPU 线程，输入 14 个 token，按 127 次解码计时。下面是一次配对实测，两个后端生成的内容有差异。

| llama.cpp 路径 | 处理输入 · token/s | 逐步生成 · token/s |
| --- | ---: | ---: |
| i9-13900 · CPU | 135.66 | **72.01** |
| UHD 770 · Metal 全卸载 | 56.72 | **30.18** |

早期另一次 `llama-bench pp512` 记录为 **438.67 token/s**，测的是一次处理 512 个输入 token。该轮仅留汇总，模型和逐轮耗时未核实。[推理计时、精度复测与上游反馈](tools/Metal3Bridge/README.md#inference)

以上是 Z690 在 macOS 26 上的分项实验。部分结果依赖专用适配，安装 XeControl Beta 不会自动获得这些能力。[可复核的数据、公开源码和仍缺的验证](tools/Metal3Bridge/)

### 让 8 个大核、16 个小核各有分工

社区的 [CpuTopologyRebuild](https://github.com/b00t0x/CpuTopologyRebuild) 从系统如何识别核心拓扑入手。MacField 的[调度补丁](patches/whateverxe/kern_hfi_sched.hpp)读取 Intel 硬件反馈，根据线程优先级向系统推荐空闲核心。我们边按方向键边采集 32 个逻辑核，活跃窗口内大核忙碌率 **62.4%**，小核 **0.53%**。这是整机活动记录，实际提速幅度还要做同条件对照。

[![i9-13900 设置 45、105、165 W 后实测 44.95、99.67、100.23 W。32 GiB 内存中，UHD 770 共享预算为 11.5 GiB。](docs/media/readings-zh.png)](docs/HFI-REVIEW.md#power)

- **功耗能按瓦设定。** 在这台配有对应驱动的机器上，除[系统电量模式](https://support.apple.com/zh-cn/101613)外，还能设置 CPU 持续和短时功耗上限。同一组 32 线程负载下，45 W 档实测 **44.95 W**。从 105 W 档切到 165 W 档，读数仅增加 0.56 W。[设置与读数](docs/HFI-REVIEW.md#power)
- **核显按需借用内存。** 32 GiB 内存上，UHD 770 的共享预算和 Metal 建议工作集都读到 **11.5 GiB**，独显显存单独计算。另一次离屏实验交接了 **43,200 帧**，最后 10,800 帧里两个进程的 Metal 分配量净增均为 **0 B**。[预算与回收实验](docs/VRAM-PRESSURE.md)

### 两块松下主板，留下两种可复用的排查方法

- **CF-SV1 改装小主机**　内屏已经拆掉，系统开机还要等它回应。无内屏版补丁跳过约 630 次超时，Type-C 接屏启动从 **38 秒缩到 16 秒**。上游现在也有通用的[无内屏选项](https://github.com/b00t0x/WhateverXe)。[这块主板](machines/cf-sv1-tgl/)还需要分别处理 Type-C 重启掉链和板载 HDMI 输出。
- **CF-SV9 笔记本**　同一版本号的两份麦克风驱动，只有一份能收音。我们在睡醒后对着内置麦说话，确认系统电平随之变化。同网同账号隔空投送也已跑通。一轮完整合盖睡眠实测 **14 小时掉电 4.1%**，开盖 **2.47 秒**唤醒。[macOS 15 对照](machines/cf-sv9-icl/)

以上区分了上游能力、社区已有案例和这里补做的实测。结果只适用于列出的硬件、构建与接线。[源码与上游致谢](THIRD_PARTY.md)

<a id="open"></a>

## 机型资料与还没打通的地方

| 平台 | 已交付 | 仍受什么限制 |
| --- | --- | --- |
| [Z690 · 13900](machines/z690-13900-rpl/) | [参考补丁与源码](patches/whateverxe/)及配置模板，5700 XT、6500 XT 结果分开记录。 | UHD 770 曾在调试投屏期间重置，原因未定。该机发送和媒体路径已停测，保留接收。[请勿主动复现](docs/CASES.md#z690-hold)。 |
| [CF-SV1 · 11 代](machines/cf-sv1-tgl/) | Type-C、HDMI 分别达到 1920×1200，提供[两种 EFI](machines/cf-sv1-tgl/RELEASES.md)。 | 仅接 HDMI 时有关机锁死风险，强制 S3 唤醒失败。社区反馈的 [CF-FV1 内屏](docs/CASES.md)仍黑。 |
| [CF-SV9 · 10 代](machines/cf-sv9-icl/) | [Sonoma 和 Sequoia 配置](machines/cf-sv9-icl/RELEASES.md)、触控板与数字麦克风记录。 | macOS 15 仍有 HiDPI 闪烁与偶发唤醒黑边，只收集自然复现。 |
| [下一阶段 · ARM macOS 27](TODO.md) | 模拟的 x86 宿主已到 `launchd`，另一条 ARM 宿主路径看到了登录输入回显。 | 真正 Intel 宿主上的首个用户进程、持续出画、键鼠交互与重启读回仍待验证。 |

[下载已脱敏的 EFI 资料](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231)前先核对主板、面板和系统版本。模板中保留身份占位值，不能直接覆盖日用 EFI。

<a id="contribute"></a>

## 用你的机器补上一个答案

**机型没列出来也欢迎。** 只有一块屏、刚走到 OpenCore，或试过一个没奏效的办法，都可以在下面的讨论里直接回复。无需写代码、安装 XeControl 或改动引导。

> 第一次参与？写下「机型与 CPU/GPU · macOS 构建号 · 接线或使用场景 · 实际看到的结果 · 还没测什么」。已有的脱敏观察就够了。请勿贴原始日志、完整 EFI 或设备标识，也不要为了复测再次触发黑屏或 GPU 重置。

### 5 个 PR，欢迎实测和代码评审

| 正在改进的工具 | 你能帮忙回答的问题 |
| --- | --- |
| [#1 · Intel 跨代兼容与 EFI](https://github.com/Audrey-cn/MacField/pull/1) | 最后能看到哪个启动画面？哪块显卡的哪个接口能出画？同代不同型号也有用。 |
| [#2 · 笔记本内屏与背光](https://github.com/Audrey-cn/MacField/pull/2) | 从固件、OpenCore 到桌面，哪一步丢了图像或背光？各品牌内屏、eDP 和拆屏改装机都欢迎。 |
| [#3 · 单屏与多屏管理](https://github.com/Audrey-cn/MacField/pull/3) | 直连或经过转接后，HiDPI 档位还在吗？亮度条动了，屏幕真的变亮了吗？ |
| [#10 · Metal 3 兼容与性能](https://github.com/Audrey-cn/MacField/pull/10) | 同一个着色器在不同 GPU 上的输出是否一致？可以用 PR 里的离线工具比对已有结果。 |
| [#11 · 本地 AI 推理速度](https://github.com/Audrey-cn/MacField/pull/11) | 同一模型和量化下，读入提示和逐个生成分别有多快？只有一个数字也可注明阶段。 |

### 6 个长期 Issue，欢迎补充案例和反例

| 研究方向 | 一条有用的观察 |
| --- | --- |
| [#4 · 大小核调度与功耗](https://github.com/Audrey-cn/MacField/issues/4) | 同一份工程编译完，耗时和实际功耗各变了多少？ |
| [#5 · 硬件编解码与剪辑](https://github.com/Audrey-cn/MacField/issues/5) | 同一段素材能播放，剪辑预览和导出也顺利吗？只收已有结果，请保留停测保护。 |
| [#6 · 睡眠与唤醒](https://github.com/Audrey-cn/MacField/issues/6) | 息屏还是整机睡眠？唤醒后，画面、键鼠、声音和网络多久回来？ |
| [#7 · macOS 原生互通](https://github.com/Audrey-cn/MacField/issues/7) | 隔空投送能看到对方，文件也收到了吗？接力、通用控制、随航任选一项。 |
| [#8 · XeControl 多端互联](https://github.com/Audrey-cn/MacField/issues/8) | 两端各用什么芯片？镜像、扩展、声音或断线恢复，哪一步顺利，哪一步卡住？ |
| [#9 · 在 Intel 上运行 ARM macOS 27](https://github.com/Audrey-cn/MacField/issues/9) | 请区分真实 Intel 宿主、模拟环境和 ARM 对照。看到了用户进程、持续出画，还是已经能操作桌面？ |

### 贡献如何认定？

从 MacField 首次公开起，**本仓或相关上游合入的 PR、经复现并采纳的 Issue、经维护者核实填补空缺的独立实测**，任一项都能获得贡献资格。同一结果只记一次。新机型、接线、系统构建或观察时长补足了空缺，可以单独认定。Star 和提交次数不计入资格。

**XeControl 2.52.1（139）及此前已有功能和对应修复持续免费，无需激活。** 若未来推出独立高级模块，符合条件的贡献者可私下提供贡献链接，核验作者身份后免费领取该模块对应大版本的个人离线授权。无订阅、无需服务器、不绑定设备。新模块和发布时间尚未确定。[完整贡献规则](CONTRIBUTING.md)

<a id="tool"></a>

## 进桌面以后，什么时候需要装 XeControl？

想知道系统实际加载了哪些驱动，或对比睡醒前后少了哪个设备时，再装 **XeControl**。它是从 MacField 开发中做出来的辅助工具，负责采集现场信息和日常硬件管理。只查机型、补丁或 EFI 副本可以跳过这一节。

[下载 XeControl Beta 1](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1) · [安装与校验](tools/XeControl/BETA.md) · [源码](tools/XeControl/) · [查看本机概览](docs/media/overview-zh.png)

1. 在目标机打开「本机概览 → 一键体检 → 体检结果 → 导出报告 → 保存诊断 ZIP」。默认文件名为 `XeControl-Diagnostics.zip`。
2. 在仓库根目录运行下面的命令。第一条读取本机报告，第二条适合手里还有一份 EFI 备份的人。把示例路径换成自己的本地路径。

```sh
python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip
python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip --efi ./backup/EFI
```

3. 如果怀疑唤醒后丢设备，分别保留正常、异常和恢复后的报告。让 MacField 对照同机、同系统构建的三份快照，再亲自确认键盘、麦克风和画面。

```sh
python3 -B scripts/macfield.py --before before.zip --report fault.zip --recheck restored.zip
```

Apple 芯片上的报告只作对照。应用不会替你改引导或安装上述实验驱动。现有功能免费，无需激活。

### 日常使用还能做什么？

**借旁边的 Mac 做副屏，各自用自己的 Apple 账户**

两端打开 **XeControl → 多端互联**，在可信局域网内直接邀请。对方接受后才传画面，无需登录同一个 Apple 账户。选「镜像」，可以只给对方看一个窗口、一块区域或整个主屏。选「扩展」，就能把自己的窗口拖到对方屏幕上。

![XeControl 多端互联，MacBook Air、Mac mini 和 HDMI 外屏并排显示，外屏处于扩展模式](docs/media/connectivity-zh.png)

<p align="center"><sub>原生界面 · 示例设备　　直连的 HDMI 外屏也有自己的卡片，右上角统一选择声音输出。</sub></p>

[苹果的隔空播放](https://support.apple.com/zh-cn/108046)也能允许同一网络上的其他人连接。XeControl 把下面几件事放进了同一次邀请和共享流程。

- **临时演示**　只分享选中的窗口，关窗就结束。接收方可以切到画中画，也能四指滑动，在全屏投影和自己的桌面间切换。
- **两块屏比例不同**　可以拉伸铺满，画面四边保留完整。
- **声音从哪里出**　支持传声时，可选本机、接收端或两端播放。单窗口和选区共享时声音留在本机。请留意选区内的通知也会入画。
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

**为什么同一块屏会两次暗得看不清？**

在 13900 上，背光已经 **100%**，但显示器对比度是 **0**。只把对比度调到 50，画面就亮了。换到 M1 Max 的 USB-C，另一次调暗来自软件，RGB 曲线把白色输出压到了 **9.77%**。复现实验中，XeControl 约 6 秒就把外屏白色输出恢复到 100%，内屏保持原样。[两次暗屏的排查过程](docs/XE-DISPLAY-MODES.md#dim)

[![XeControl 图形与显示页，内外屏独立的分辨率、HiDPI、刷新率和亮度](docs/media/graphics-zh.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>XeControl 原生界面 · 示例设备与场景　　<a href="docs/media/overview-zh.png">查看本机概览</a>　　<a href="docs/XE-DISPLAY-MODES.md">逐屏管理指南</a></sub></p>

[系统显示器设置](https://support.apple.com/zh-cn/guide/mac-help/mh40768/mac)可以调整排列、镜像和分辨率。在 XeControl 里，亮度快捷键还可以跟着[鼠标或前台窗口](tools/XeControl/DisplayHotKeys.swift)走。换到另一张桌子，可以一次预览保存好的屏幕排列和模式，15 秒内不确认就自动还原。

<details>
<summary>展开查看办公桌与阅读场景</summary>

![XeControl 宽屏布局，左侧显示器设置与右侧场景预览](docs/media/scenes-zh.png)

[场景保存与恢复逻辑](tools/XeControl/DisplayScenes.swift)

</details>

<details>
<summary>菜单栏里的性能面板和五种图标状态</summary>

<p align="center">
  <img src="docs/media/metrics-zh.gif" width="48%" alt="原生菜单面板演示，CPU、GPU、内存和上下行网速随样本更新">
  &nbsp;
  <img src="docs/media/status-zh.gif" width="48%" alt="交叉滑轨图标在日常、收到投屏邀请、暂停、记录与屏幕常亮五种状态间切换">
</p>

左侧用示例数据演示原生性能面板最近 60 秒的变化。右侧把同一枚菜单栏图标的五种状态放在一起对比，右上角的滑钮会随邀请、暂停、记录和常亮状态变化。

</details>

## 把修复带回上游，让下一台机器也能用上

「OpenCore 里内屏还亮着，进系统才黑，外接 HDMI 一直正常。」这样一句话，就能帮下一位拿到同款笔记本的人缩小排查范围。**哪怕只找到了故障出现的那一步，也欢迎你写下来。**

如果问题出在 [WhateverXe](https://github.com/b00t0x/WhateverXe)、[llama.cpp](https://github.com/ggml-org/llama.cpp) 等上游项目，欢迎先查已有讨论，补一组独立对照，或按项目规范提交最小复现或修复。把公开链接和你机器上的结果贴回[对应讨论](#contribute)。**上游合入的相关 PR 在这里同样算贡献，无需重复提交。**

[分享一次实测](#contribute) · [报告新问题](https://github.com/Audrey-cn/MacField/issues/new/choose) · [提交改进](https://github.com/Audrey-cn/MacField/compare)

---

[返回入门](#start) · [开发清单](TODO.md) · [报告问题](https://github.com/Audrey-cn/MacField/issues/new/choose) · [参与贡献](CONTRIBUTING.md) · [维护者 Audrey-cn](https://github.com/Audrey-cn)
