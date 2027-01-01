<div align="center">

<img src="docs/media/hero-zh.png" width="100%" alt="MacField · Intel 平台的 macOS 26 硬件突破与开发手册" />

<br />

# ⚡ MacField

**把 Intel 10–14 代黑苹果，从「能亮机」推进到「全栈实证、超越原生边界」的开源硬件工程实验室。**

**简体中文** · [**English**](README.en.md) · [**3 分钟上手**](#start) · [**交给 AI Agent**](#agent) · [**6 项社区突破**](#breakthroughs) · [**Metal 3 & 推理**](#metal3) · [**XeControl 控制台**](#tool) · [**参与共建**](#contribute)

<br />

[![macOS 26 Tahoe](https://img.shields.io/badge/macOS_26_Tahoe-Silicon_Verified-10B981?style=for-the-badge&logo=apple&logoColor=white)](#breakthroughs)
[![Intel 10th-14th Gen](https://img.shields.io/badge/Intel_10th--14th_Gen-UHD_770_%2B_RX_5700_XT-0071C5?style=for-the-badge&logo=intel&logoColor=white)](#platforms)
[![Metal 3 CCS_E](https://img.shields.io/badge/Metal_3_%2B_CCS__E-63.65_GB%2Fs_(%2B54.6%25)-6366F1?style=for-the-badge)](#metal3)
[![XeControl Beta](https://img.shields.io/badge/XeControl-v2.52.1_Beta_1-0EA5E9?style=for-the-badge)](#tool)
[![License MIT](https://img.shields.io/badge/License-MIT-AC162C?style=for-the-badge)](./LICENSE)

<br />

| ⚡ [`63.65 GB/s`](./tools/Metal3Bridge/README.md#textures) | 🎨 [`70/70 · 5,920 B`](./tools/Metal3Bridge/README.md#native) | 🖥️ [`双卡 0 花屏`](./docs/DUAL-GPU.md) | 🔥 [`44.95 W`](./docs/HFI-REVIEW.md#power) |
| :---: | :---: | :---: | :---: |
| **UHD 770 `CCS_E` 压缩**<br /><sub>渐变 `+54.6%` · 噪声无回退</sub> | **Blender EEVEE & M1 对齐**<br /><sub>70 管线全过 · 着色器逐字节一致</sub> | **RX 5700 XT ⇄ UHD 770**<br /><sub>双 Metal 3 · 双向热拔插清晰</sub> | **内核 `MSR 0x610` 真锁瓦**<br /><sub>45 W 满载实测 · HFI 大小核调度</sub> |

</div>

---

## 🚀 为什么是 MacField？我们突破了社区哪些无人做到的边界？

<a id="breakthroughs"></a>

大多数黑苹果仓库只丢出一份绑定单一主板的 EFI。**MacField 把 EFI 视作薄配置层，把真正的硅片级工程、诊断工具链与可复现证据沉淀下来**——覆盖从 OpenCore 引导、双卡热拔插、Metal 3 着色器翻译、逐纹理显存压缩、大小核硬件调度，到跨端局域网副屏的完整链路：

| # | 社区长期痛点 / 空白 | MacField 实机突破（均附源码与收据） | 关键证据 |
| :---: | :--- | :--- | :--- |
| **1** | 13 代桌面 UHD 770 社区仅见虚拟机直通，裸机双卡热拔插核显必花屏 | **13 代 i9-13900 + Z690 实体机双卡满血共存**（UHD 770 `11.5 GiB` + RX 5700 XT `8 GB` 双 Metal 3）；定位无头核显热拔插错配 `Tile-X`，修正 `AAPL,GfxYTile` 后实现 **HDMI 双向热拔插零花屏**，主屏 2560×1440 + 副屏 1920×1200 同时原生 2× HiDPI | [双显卡排障](docs/DUAL-GPU.md) · [逐屏记录](docs/XE-DISPLAY-MODES.md#dual) |
| **2** | Intel Gen12 在 Tahoe 上跑 Metal 3 频发 `IGC status 8`、Blender/Godot 崩溃 | **系统级 Metal 3 + MSL 3.0–3.2 Lowering**：与 M1 Max 原生 MSL 3.2 跑同输入校验 **5,920 / 5,920 字节 100% 一致**；修复 Blender 4.2.5 EEVEE Next **70/70 管线全编译出图**（192 次阴影调度全满 32×32）；Godot 4.3 `Mobile` / `Forward+` 重开逐字节复现 | [Metal3Bridge 证据](tools/Metal3Bridge/README.md#native) |
| **3** | Gen12 开启 `CCS_E` 压缩后渐变提速但随机噪声带宽倒退 | **首创分配前抽样逐纹理 `CCS_E` 策略**：4096² 私有纹理渐变飙至 **`63.65 GB/s`（`+54.6%`）**，同时噪声从默认 `39.70` 拉回 **`41.42 GB/s`**（与禁用 CCS 的 `41.34 GB/s` 接近，限旧实验分配器） | [逐纹理策略实测](tools/Metal3Bridge/README.md#textures) |
| **4** | 12–14 代混合核调度依赖静态拓扑伪装，且 macOS 无法按瓦控制 Intel 功耗 | **Intel HFI 硬件反馈感知调度 + 内核 `MSR 0x610` 硬件锁瓦**：读取硬件能效表按优先级分派 P/E 核（活跃窗口大核 `62.4%` vs 小核 `0.53%`）；45 W 档 32 线程满载实测 **`44.95 W`**；UHD 770 共享预算扩至 **`11.5 GiB`**，43,200 帧离屏压力最后 10,800 帧净增 **`0 B`** | [调度与功耗实测](docs/HFI-REVIEW.md#power) · [显存回收](docs/VRAM-PRESSURE.md) |
| **5** | 笔记本/拆屏机缺内屏卡启动 38 秒、麦克风同版本号失灵无从下手 | **三代实机跨代排障范式**：CF-SV1（11 代）跳过 ~630 次内屏超时，Type-C 启动 **`38 s → 16 s`**；CF-SV9（10 代）实测合盖睡眠 **14 小时掉电 4.1% / 2.47 s 唤醒**；总结完整「症状 → 只读命令 → 秒杀解法」急救手册 | [CF-SV1](machines/cf-sv1-tgl/) · [CF-SV9](machines/cf-sv9-icl/) · [急救手册](docs/TROUBLESHOOTING-PLAYBOOK.md) |
| **6** | 黑苹果排障高度依赖老手肉眼猜参数，且跨 Mac 协同比苹果原生受限 | **原生控制中心 `XeControl` + AI-Ready 诊断闭环**：离线即可用 `macfield.py` 审计 EFI 与启动阶段；进桌面后一键导出脱敏诊断 ZIP 交给任意 AI Agent；内置**免同账号局域网扩展副屏**、逐屏 HiDPI/暗屏自愈与场景切换 | [XeControl Beta 1](#tool) · [交给 Agent](#agent) |

---

<a id="metal3"></a>

## 🔬 实机硬核数据与视觉收据（Real-Silicon Receipts）

### 1. UHD 770 Metal 3 精度、3D 引擎与逐纹理 `CCS_E` 压缩

<table>
  <tr>
    <td align="center" width="50%">
      <a href="tools/Metal3Bridge/README.md#native">
        <img src="docs/media/shader-zh.png" width="100%" alt="UHD 770 与 M1 Max 着色器逐字节对齐 5,920 / 5,920 字节" />
      </a><br />
      <strong>🎯 M1 Max vs UHD 770 逐字节对齐</strong><br />
      <sub>统一 8 路归约后 <code>5,920 / 5,920</code> 字节完全一致 · <a href="tools/Metal3Bridge/README.md#native">查看原始比对</a></sub>
    </td>
    <td align="center" width="50%">
      <a href="tools/Metal3Bridge/evidence/texture-policy.csv">
        <img src="docs/media/texture-policy-zh.png" width="100%" alt="UHD 770 4096x4096 逐纹理 CCS_E 压缩吞吐对比" />
      </a><br />
      <strong>⚡ 逐纹理 <code>CCS_E</code> 压缩（4096² 私有纹理）</strong><br />
      <sub>渐变 <code>63.65 GB/s (+54.6%)</code> · 噪声 <code>41.42 GB/s</code> · 旧实验分配器 · <a href="tools/Metal3Bridge/README.md#textures">实测方法</a></sub>
    </td>
  </tr>
</table>

| 真实重负载 | i9-13900 + UHD 770 实机表现 | 详情 |
| :--- | :--- | :--- |
| **Blender 4.2.5 · EEVEE Next** | 攻克材质原子编译失败，**70/70 管线全通过并出图**；修复 192 次阴影调度线程组退化，全部满血 `32×32` | [Metal3Bridge#blender](tools/Metal3Bridge/README.md#blender) |
| **Godot 4.3 · 3D PBR 场景** | 补齐计算态兜底与 Metal 3.1 `attributeStride` 桥接，`Mobile` 与 `Forward+` 均正常渲染且两次重开逐字节一致 | [Metal3Bridge#apps](tools/Metal3Bridge/README.md#apps) |
| **XePlay Direct · D3D11** | 采样窗口 61,440 像素零差异，8 帧 GPU 间接绘制与参考一致。支持独立安装与回退 | [源码与实机图](tools/XePlay/) |
| **Metal 小块读回** | 8 KiB 直读中位耗时降 19.78%，分段和大图未提速 | [代码与 276 帧对照](tools/Metal3Bridge/Readback/) |
| **llama.cpp · Qwen2.5-0.5B Q4_K_M** | 核显全卸载 **25/25 层**（`56.72` prefill / `30.18` gen tok/s；同机 CPU 为 `135.66` / `72.01` tok/s，**纯文本生成实测 CPU 更快**），两条提示对照独立浮点参考匹配 **24/24、128/128** | [推理计时与精度](tools/Metal3Bridge/README.md#inference) |

> 注：以上属 Z690 + macOS 26 分项实测，部分能力依赖专用适配，安装 XeControl Beta 不会自动开启实验驱动。

### 2. 12–14 代混合核调度、硬件真锁瓦与零泄漏显存压力

<p align="center">
  <a href="docs/HFI-REVIEW.md#power">
    <img src="docs/media/readings-zh.png" width="82%" alt="i9-13900 45W/105W/165W 实测功耗与 11.5 GiB 共享显存预算" />
  </a>
</p>

- **真硬件锁瓦**：45 W / 105 W / 165 W 三档 32 线程同负载实测 **`44.95 W` / `99.67 W` / `100.23 W`**。
- **大小核硬件协同**：活跃交互窗口大核忙碌率 **`62.4%`**、小核 **`0.53%`**；共享显存预算达 **`11.5 GiB`**，43,200 帧双进程离屏交接尾段 10,800 帧净增 **`0 B`**（[显存压力实验](docs/VRAM-PRESSURE.md)）。

---

<a id="start"></a>

## 🧭 3 分钟上手：按你手头的状态直接切入

**机器还没进桌面也能用**——查兼容、审 EFI、按启动阶段排错都不需要先装 App。

| 你当前的状态 | 立刻做什么 | 直达入口 |
| :--- | :--- | :--- |
| **还在选硬件 / 评估可行性** | 按 CPU、显卡、接口和系统版本查相近实测样本 | [实测矩阵](docs/CASES.md) · [从零复现指南](docs/REPRODUCE-FROM-SCRATCH.md) |
| **已有 EFI，准备上机试跑** | 先备份可启动原件 + 备好救援盘，离线检查驱动冲突与内核版本 | [核对 EFI](docs/EFI-MANAGER.md) · [30 秒回滚指南](docs/EFI-ROLLBACK.md) |
| **卡白苹果 / 黑屏 / 花屏** | 记下最后画面与上一次改动，按症状直接查秒杀方案 | [故障排障与急救手册](docs/TROUBLESHOOTING-PLAYBOOK.md) · [双显卡专题](docs/DUAL-GPU.md) |
| **已进桌面，想体检与调优** | 跑一次只读体检，核对显示、HiDPI、音视频与睡醒 | [显示与 HiDPI](docs/XE-DISPLAY-MODES.md) · [唤醒审计](docs/WAKE-AUDIT.md) · [安装 XeControl](#tool) |

```sh
# 离线零风险体检：查看全代兼容矩阵 / 排查「系统接管显示黑屏」阶段
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
```

<a id="agent"></a>

### 🤖 直接交给你的 AI Agent 帮你排障

把本仓库目录交给任意 AI 编程助手（Antigravity / Codex / Claude Code），复制下面这段提示词即可启动**只读取证 + 可撤销排障**：

> 先读 [AGENTS.md](AGENTS.md) 和 [docs/TROUBLESHOOTING-PLAYBOOK.md](docs/TROUBLESHOOTING-PLAYBOOK.md)。我的机型/主板是〔填写〕，CPU 和显卡是〔填写〕，显示器接在〔接口〕，系统版本是〔填写〕。最近改了〔填写〕，现在停在〔最后画面或现象〕。请用 MacField 做只读排查，找出最接近的实测案例并标明差异，给我一个可撤销的下一步、停止条件、回滚方法与验收标准。

<details>
<summary>展开查看 Agent 专用的 JSON 离线检查命令</summary>

```sh
python3 -B scripts/macfield.py --matrix --json
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0 --json
```

公开反馈请只贴[脱敏摘要](CONTRIBUTING.md)，原始日志与完整 EFI 请留在本地。

</details>

---

<a id="tool"></a>

## 🛠️ XeControl 2.52.1 Beta 1 · 原生硬件控制台与跨端副屏

从 MacField 实战中生长出来的 macOS 原生 SwiftUI 控制台（Intel & Apple Silicon 双架构，**现有全部功能免费、无需激活**）：

[**下载 XeControl Beta 1**](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1) · [**安装与校验**](tools/XeControl/BETA.md) · [**完整源码**](tools/XeControl/)

<table>
  <tr>
    <td align="center" width="50%">
      <a href="docs/media/connectivity-zh.png">
        <img src="docs/media/connectivity-zh.png" width="100%" alt="XeControl 多端互联与局域网扩展副屏" />
      </a><br />
      <strong>📡 免同账号 · 局域网扩展副屏与窗口投屏</strong><br />
      <sub>支持跨 Apple ID 邀请 · 单窗/选区/扩展 · 自适应码率帧控与音画同步</sub>
    </td>
    <td align="center" width="50%">
      <a href="docs/media/graphics-zh.png">
        <img src="docs/media/graphics-zh.png" width="100%" alt="XeControl 逐屏分辨率、HiDPI、亮度与暗屏自愈" />
      </a><br />
      <strong>🖥️ 逐屏 HiDPI · 暗屏自愈 · 一键桌景切换</strong><br />
      <sub>硬件/软件暗屏 6 秒自动恢复 · 15 秒未确认自动回退防黑屏</sub>
    </td>
  </tr>
</table>

<details>
<summary>展开查看：一键导出 AI 诊断包、桌面场景预览、菜单栏实时面板与实测延迟数据</summary>

1. **三快照回归诊断**：在 XeControl 导出 `XeControl-Diagnostics.zip`，即可用 CLI 对比「正常 → 异常 → 恢复」三份同机快照：
   ```sh
   python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip --efi ./backup/EFI
   python3 -B scripts/macfield.py --before before.zip --report fault.zip --recheck restored.zip
   ```
2. **局域网副屏实测延迟**（SV9 ⇄ M1 Max）：623 秒真实扩展桌面采集到入队中位数 **`56.42 ms`**，双向音画同步中位数 **`10.78 ms` / `13.46 ms`**（[详情](docs/CASES.md#lan)）。
3. **菜单栏实时性能面板 & 5 态自适应图标**：

<p align="center">
  <img src="docs/media/metrics-zh.gif" width="48%" alt="菜单栏 60 秒实时性能曲线" />
  &nbsp;
  <img src="docs/media/status-zh.gif" width="48%" alt="菜单栏图标五种工作状态" />
</p>

<p align="center">
  <a href="docs/media/overview-zh.png">查看本机概览截图</a> · <a href="docs/media/scenes-zh.png">查看多屏场景截图</a>
</p>

</details>

---

<a id="platforms"></a>
<a id="open"></a>

## 💻 跨代实机矩阵与坦诚边界（已打通 vs 尚待攻克）

| 平台 | 已交付成果 | 当前已知边界（不藏短板） |
| :--- | :--- | :--- |
| [**Z690 · i9-13900**](machines/z690-13900-rpl/) | [参考补丁](patches/whateverxe/) + 脱敏模板；UHD 770 + RX 5700 XT 双卡共存与热插拔 0 花屏、Metal 3、HFI、锁瓦 | UHD 770 曾在调试投屏与媒体压测期间重置，发送与媒体压测仍保留停测保护（[说明](docs/CASES.md#z690-hold)） |
| [**CF-SV1 · 11 代**](machines/cf-sv1-tgl/) | Type-C / HDMI 均达 1920×1200，无内屏改装启动 `38 s → 16 s`（[双版本 EFI](machines/cf-sv1-tgl/RELEASES.md)） | 仅接 HDMI 关机存在锁死风险，强制 S3 唤醒未过；社区反馈的 CF-FV1 内屏仍黑 |
| [**CF-SV9 · 10 代**](machines/cf-sv9-icl/) | Sonoma / Sequoia 完整配置（[RELEASES](machines/cf-sv9-icl/RELEASES.md)）、数字麦与 14h/4.1% 睡眠实测 | macOS 15 偶发 HiDPI 闪烁与唤醒黑边 |
| [**下一阶段 · ARM macOS 27**](TODO.md) | 模拟 x86 宿主已抵 `launchd`，ARM 宿主对照已见登录回显 | 真实 Intel 宿主首个用户进程、持续出画与键鼠交互待攻克 |

> 下载脱敏 EFI 参考包：[efi-20261231](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231)（内含占位三码，**切勿直接覆盖日用 EFI**）。

---

<a id="contribute"></a>

## 🤝 参与社区共建（11 条开放课题）

无论你的机器刚走到 OpenCore，还是只多了一台不同主板/显示器，**一条脱敏的真实观察就能帮后来者少踩一天坑**。

- **5 个开放 PR**：[#1 跨代兼容与 EFI](https://github.com/Audrey-cn/MacField/pull/1) · [#2 笔记本内屏与背光](https://github.com/Audrey-cn/MacField/pull/2) · [#3 单屏与多屏管理](https://github.com/Audrey-cn/MacField/pull/3) · [#10 Metal 3 兼容与性能](https://github.com/Audrey-cn/MacField/pull/10) · [#11 本地 AI 推理](https://github.com/Audrey-cn/MacField/pull/11)
- **6 个长期 Issue**：[#4 大小核与功耗](https://github.com/Audrey-cn/MacField/issues/4) · [#5 硬件编解码与剪辑](https://github.com/Audrey-cn/MacField/issues/5) · [#6 睡眠与唤醒](https://github.com/Audrey-cn/MacField/issues/6) · [#7 macOS 原生互通](https://github.com/Audrey-cn/MacField/issues/7) · [#8 XeControl 多端互联](https://github.com/Audrey-cn/MacField/issues/8) · [#9 Intel 运行 ARM macOS 27](https://github.com/Audrey-cn/MacField/issues/9)

[提交游戏实测](https://github.com/Audrey-cn/MacField/issues/new?template=game-compatibility.yml) · 用你已有的游戏即可。请写明实际渲染卡、渲染路径和最后正常的画面。已向上游反馈的可以直接附链接。

> **贡献权益**：本仓或上游（[WhateverXe](https://github.com/b00t0x/WhateverXe) / [llama.cpp](https://github.com/ggml-org/llama.cpp)）合入的 PR、采纳的 Issue 或核实的独立实测均计入贡献资格。**XeControl 2.52.1 及此前全部功能持续免费**；若未来推出独立高级模块，符合条件的贡献者可免费获赠对应大版本个人离线授权（[完整规则](CONTRIBUTING.md) · [上游致谢](THIRD_PARTY.md)）。

---

<div align="center">

[回到顶部](#) · [开发清单](TODO.md) · [排障手册](docs/TROUBLESHOOTING-PLAYBOOK.md) · [报告问题](https://github.com/Audrey-cn/MacField/issues/new/choose) · [维护者 Audrey-cn](https://github.com/Audrey-cn)

</div>
