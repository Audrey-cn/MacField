<div align="center">

<img src="docs/media/hero-en.png" width="100%" alt="MacField · Hardware Breakthroughs & macOS 26 Engineering Field Guide for Intel Platforms" />

<br />

# ⚡ MacField

**Pushing 10th–14th Gen Intel Hackintosh beyond "it boots" — into silicon-verified Metal 3, dual-GPU hotplug, hybrid scheduling, and AI-assisted diagnostics on macOS 26 Tahoe.**

[**简体中文**](README.md) · **English** · [**Quick Start**](#start) · [**Hand Off to Agent**](#agent) · [**6 Breakthroughs**](#breakthroughs) · [**Metal 3 & Inference**](#metal3) · [**XeControl**](#tool) · [**Contribute**](#contribute)

<br />

[![macOS 26 Tahoe](https://img.shields.io/badge/macOS_26_Tahoe-Silicon_Verified-10B981?style=for-the-badge&logo=apple&logoColor=white)](#breakthroughs)
[![Intel 10th-14th Gen](https://img.shields.io/badge/Intel_10th--14th_Gen-UHD_770_%2B_RX_5700_XT-0071C5?style=for-the-badge&logo=intel&logoColor=white)](#platforms)
[![Metal 3 CCS_E](https://img.shields.io/badge/Metal_3_%2B_CCS__E-63.65_GB%2Fs_(%2B54.6%25)-6366F1?style=for-the-badge)](#metal3)
[![XeControl Beta](https://img.shields.io/badge/XeControl-v2.52.1_Beta_1-0EA5E9?style=for-the-badge)](#tool)
[![License MIT](https://img.shields.io/badge/License-MIT-AC162C?style=for-the-badge)](./LICENSE)

<br />

| ⚡ [`63.65 GB/s`](./tools/Metal3Bridge/README.md#textures) | 🎨 [`70/70 · 5,920 B`](./tools/Metal3Bridge/README.md#native) | 🖥️ [`Dual-GPU Hotplug`](./docs/DUAL-GPU.md) | 🔥 [`44.95 W`](./docs/HFI-REVIEW.md#power) |
| :---: | :---: | :---: | :---: |
| **UHD 770 `CCS_E` Policy**<br /><sub>`+54.6%` Gradient · Zero Noise Drop</sub> | **Blender EEVEE & M1 Parity**<br /><sub>70 Pipelines · Byte-Exact Shaders</sub> | **RX 5700 XT ⇄ UHD 770**<br /><sub>Dual Metal 3 · Zero-Artifact Swap</sub> | **Kernel `MSR 0x610` PL1**<br /><sub>45 W Exact Clamp · HFI P/E Sched</sub> |

</div>

---

## 🚀 Why MacField? 6 Community-First Breakthroughs

<a id="breakthroughs"></a>

Most Hackintosh repositories drop a single-motherboard EFI dump and stop there. **MacField treats EFI as a thin configuration layer and ships reusable silicon-level breakthroughs, diagnostics, and verifiable receipts** across Intel 10th–14th Gen macOS 26 Tahoe (with macOS 15 kept as a baseline):

| # | Long-Standing Community Gap | MacField Real-Silicon Breakthrough | Receipts |
| :---: | :--- | :--- | :--- |
| **1** | 13th Gen desktop UHD 770 only shown in VM passthrough; dual-GPU HDMI hotplug corrupts Intel scanout | **Bare-metal Z690 + i9-13900 Dual-GPU Metal 3** (UHD 770 `11.5 GiB` + RX 5700 XT `8 GB`); diagnosed headless hotplug `Tile-X` mismatch and fixed with `AAPL,GfxYTile` for **zero-artifact bidirectional HDMI hotplug**, plus dual-screen native 2× HiDPI (`2560×1440` + `1920×1200`) | [Dual-GPU](docs/DUAL-GPU.md) · [Displays](docs/XE-DISPLAY-MODES.md#dual) |
| **2** | Intel Gen12 Metal 3 hits `IGC status 8` and crashes Blender / Godot on Tahoe | **System-level Metal 3 + MSL 3.0–3.2 Lowering**: matched M1 Max native MSL 3.2 **5,920 / 5,920 bytes identically** under matched 8-lane reduction; **Blender 4.2.5 EEVEE Next 70/70 pipelines compiled & rendered** (all 192 shadow dispatches at full `32×32`); **Godot 4.3 `Mobile` & `Forward+`** byte-exact across relaunches | [Metal3Bridge](tools/Metal3Bridge/README.md#native) |
| **3** | Enabling Gen12 `CCS_E` boosts gradients but regresses random-noise copy throughput | **Per-texture pre-allocation sampling `CCS_E` policy**: 4096² gradient copies hit **`63.65 GB/s` (`+54.6%`)** while random noise recovers from `39.70` to **`41.42 GB/s`** (near the `41.34 GB/s` disabled baseline on the earlier experimental allocator) | [Texture Policy](tools/Metal3Bridge/README.md#textures) |
| **4** | 12th–14th Gen hybrid scheduling relies on static topology hacks; no native per-watt Intel power clamping | **Intel HFI Hardware-Feedback Scheduling + Kernel `MSR 0x610` Power Limits**: active-window busy rate **`62.4%` P-core vs `0.53%` E-core**; 45 W clamp holds **`44.95 W`** under 32-thread load; UHD 770 shared budget scaled to **`11.5 GiB`** with **`0 B`** net growth across the final 10,800 of 43,200 offscreen frames | [HFI & Power](docs/HFI-REVIEW.md#power) · [VRAM](docs/VRAM-PRESSURE.md) |
| **5** | Headless/panel-removed laptops stall 38s on boot; identical audio kext versions fail silently | **Cross-generation field playbooks**: CF-SV1 (11th Gen) skips ~630 panel timeouts (**`38 s → 16 s`** USB-C boot); CF-SV9 (10th Gen) achieves **4.1% drain over 14h lid-closed sleep / 2.47 s wake**; unified symptom-first recovery playbook | [CF-SV1](machines/cf-sv1-tgl/) · [CF-SV9](machines/cf-sv9-icl/) · [Playbook](docs/TROUBLESHOOTING-PLAYBOOK.md) |
| **6** | Debugging Hackintosh issues requires guesswork; cross-Mac continuity is restricted | **Native `XeControl` + AI-Ready Diagnostic Loop**: offline `macfield.py` audits EFIs and boot stages before desktop; 1-click redacted diagnostic ZIP for any AI Agent; **cross-Apple-ID LAN extended display**, per-display HiDPI, and 6-second dim-screen recovery | [XeControl Beta 1](#tool) · [Agent Workflow](#agent) |

---

<a id="metal3"></a>

## 🔬 Real-Silicon Benchmarks & Visual Receipts

### 1. UHD 770 Metal 3 Fidelity, 3D Engines & Per-Texture `CCS_E`

<table>
  <tr>
    <td align="center" width="50%">
      <a href="tools/Metal3Bridge/README.md#native">
        <img src="docs/media/shader-en.png" width="100%" alt="UHD 770 vs M1 Max byte-exact 5,920/5,920 shader match" />
      </a><br />
      <strong>🎯 M1 Max vs UHD 770 Byte-Exact Parity</strong><br />
      <sub><code>5,920 / 5,920</code> bytes identical under matched 8-lane reduction · <a href="tools/Metal3Bridge/README.md#native">Details</a></sub>
    </td>
    <td align="center" width="50%">
      <a href="tools/Metal3Bridge/evidence/texture-policy.csv">
        <img src="docs/media/texture-policy-en.png" width="100%" alt="UHD 770 4096x4096 per-texture CCS_E throughput" />
      </a><br />
      <strong>⚡ Per-Texture <code>CCS_E</code> Policy (4096² Private Textures)</strong><br />
      <sub>Gradient <code>63.65 GB/s (+54.6%)</code> · Noise <code>41.42 GB/s</code> · earlier allocator · <a href="tools/Metal3Bridge/README.md#textures">Method</a></sub>
    </td>
  </tr>
</table>

| Workload | i9-13900 + UHD 770 Result | Details |
| :--- | :--- | :--- |
| **Blender 4.2.5 · EEVEE Next** | Fixed material atomic compile failure: **70/70 pipelines compiled & rendered**; fixed 192 shadow dispatches back to full `32×32` threadgroups | [Metal3Bridge#blender](tools/Metal3Bridge/README.md#blender) |
| **Godot 4.3 · 3D PBR Scene** | Fixed compute PSO fallback & Metal 3.1 `attributeStride` bridge; `Mobile` & `Forward+` render byte-identically across relaunches | [Metal3Bridge#apps](tools/Metal3Bridge/README.md#apps) |
| **XePlay Direct · D3D11** | All 61,440 sampled pixels matched. Eight GPU-driven frames matched the reference. Separate install and rollback | [Source and hardware images](tools/XePlay/) |
| **Metal readback** | Median 8 KiB direct latency fell 19.78%. No gain on staged or large copies | [Code and 276 frames](tools/Metal3Bridge/Readback/) |
| **llama.cpp · Qwen2.5-0.5B Q4_K_M** | **25/25 layers** offloaded to UHD 770 (`56.72` prefill / `30.18` gen tok/s; CPU on same rig hits `135.66` / `72.01` tok/s — **CPU is faster for text generation**); matched float reference **24/24 & 128/128** token IDs | [Inference Notes](tools/Metal3Bridge/README.md#inference) |

> Note: These are isolated Z690 macOS 26 hardware experiments; installing XeControl Beta does not automatically enable experimental drivers.

### 2. Hybrid P/E Scheduling, Hardware Power Clamping & Zero-Leak VRAM

<p align="center">
  <a href="docs/HFI-REVIEW.md#power">
    <img src="docs/media/readings-en.png" width="82%" alt="i9-13900 45W/105W/165W measured power and 11.5 GiB shared GPU budget" />
  </a>
</p>

- **True Hardware Power Clamping**: 45 W / 105 W / 165 W presets measured **`44.95 W` / `99.67 W` / `100.23 W`** under identical 32-thread load.
- **Hybrid Core & VRAM Discipline**: Active-window P-core busy **`62.4%`** vs E-core **`0.53%`**; **`11.5 GiB`** shared GPU budget with **`0 B`** net allocation growth across the final 10,800 of 43,200 offscreen frames ([VRAM Study](docs/VRAM-PRESSURE.md)).

---

<a id="start"></a>

## 🧭 Quick Start (Works Even Before Reaching Desktop)

| Where You Are | First Step | Entry |
| :--- | :--- | :--- |
| **Evaluating hardware** | Compare CPU, GPU, display outputs, and macOS build | [Field Matrix](docs/CASES.md) · [Reproduce from Scratch](docs/REPRODUCE-FROM-SCRATCH.md) |
| **Preparing an EFI** | Back up a bootable copy & rescue USB; audit kexts/ACPI offline | [EFI Audit](docs/EFI-MANAGER.md) · [Rollback Guide](docs/EFI-ROLLBACK.md) |
| **Boot hang / Black screen / Stripes** | Note the last visible stage and last change; follow symptom playbook | [Troubleshooting Playbook](docs/TROUBLESHOOTING-PLAYBOOK.md) · [Dual-GPU](docs/DUAL-GPU.md) |
| **Already on Desktop** | Run read-only checkup, verify HiDPI, audio, and wake reliability | [Display Modes](docs/XE-DISPLAY-MODES.md) · [Wake Audit](docs/WAKE-AUDIT.md) · [XeControl](#tool) |

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
```

<a id="agent"></a>

### 🤖 Hand Off to Your AI Agent

Give your AI coding agent this repository and paste:

> Read [AGENTS.md](AGENTS.md) and [docs/TROUBLESHOOTING-PLAYBOOK.md](docs/TROUBLESHOOTING-PLAYBOOK.md) first. My machine/board is [fill in], CPU & GPU are [fill in], display port is [fill in], macOS build is [fill in]. Last change: [fill in]. Current symptom: [fill in]. Perform a read-only MacField lookup, compare against the closest verified case, and give me one reversible next step, stop condition, rollback path, and verification gate.

---

<a id="tool"></a>

## 🛠️ XeControl 2.52.1 Beta 1 · Native Control Center & LAN Display

Built directly out of MacField fieldwork (Intel & Apple Silicon, **all current features free, no activation required**):

[**Download XeControl Beta 1**](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1) · [**Install & Verify**](tools/XeControl/BETA.md) · [**Source Code**](tools/XeControl/)

<table>
  <tr>
    <td align="center" width="50%">
      <a href="docs/media/connectivity-en.png">
        <img src="docs/media/connectivity-en.png" width="100%" alt="XeControl Device Hub & LAN Extended Display" />
      </a><br />
      <strong>📡 Cross-Account LAN Extended Display & Window Sharing</strong><br />
      <sub>No shared Apple ID required · Window/region/extended modes · Adaptive pacing & A/V sync</sub>
    </td>
    <td align="center" width="50%">
      <a href="docs/media/graphics-en.png">
        <img src="docs/media/graphics-en.png" width="100%" alt="XeControl Per-Display HiDPI, Brightness & Dim-Screen Recovery" />
      </a><br />
      <strong>🖥️ Per-Display HiDPI · 6s Dim-Screen Recovery · Desk Scenes</strong><br />
      <sub>Auto-recovers hardware/software dimming · 15-second safe auto-revert</sub>
    </td>
  </tr>
</table>

<details>
<summary>Expand: Diagnostic ZIP workflow, measured LAN latency & menu bar live monitors</summary>

```sh
python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip --efi ./backup/EFI
python3 -B scripts/macfield.py --before before.zip --report fault.zip --recheck restored.zip
```

Measured LAN extended display (SV9 ⇄ M1 Max, 623s session): median capture-to-enqueue **`56.42 ms`**, bidirectional A/V sync median **`10.78 ms` / `13.46 ms`** ([Cases](docs/CASES.md#lan)).

<p align="center">
  <img src="docs/media/metrics-en.gif" width="48%" alt="Menu bar 60s live performance monitor" />
  &nbsp;
  <img src="docs/media/status-en.gif" width="48%" alt="Adaptive menu bar status icon states" />
</p>

</details>

---

<a id="platforms"></a>
<a id="open"></a>

## 💻 Cross-Generation Matrix & Honest Boundaries

| Platform | Delivered | Open Limitations |
| :--- | :--- | :--- |
| [**Z690 · i9-13900**](machines/z690-13900-rpl/) | [Patches](patches/whateverxe/) + sanitized template; UHD 770 + RX 5700 XT dual-GPU hotplug, Metal 3, HFI, PL1 clamp | UHD 770 had resets during sender/media stress; media hold preserved ([Details](docs/CASES.md#z690-hold)) |
| [**CF-SV1 · 11th Gen**](machines/cf-sv1-tgl/) | 1920×1200 via USB-C & HDMI; panel-less boot **`38 s → 16 s`** ([EFI Releases](machines/cf-sv1-tgl/RELEASES.md)) | HDMI-only shutdown hang risk; forced S3 wake fails; CF-FV1 internal panel remains black |
| [**CF-SV9 · 10th Gen**](machines/cf-sv9-icl/) | Sonoma & Sequoia configs ([RELEASES](machines/cf-sv9-icl/RELEASES.md)), digital mic, 14h / 4.1% sleep | Occasional HiDPI flicker & wake border on macOS 15 |
| [**Next Phase · ARM macOS 27**](TODO.md) | Emulated x86 host reached `launchd`; ARM host reference reached login echo | First user process, sustained display & HID on bare-metal Intel host pending |

Sanitized EFI reference release: [efi-20261231](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231) (placeholder identity values — never overwrite your working EFI directly).

---

<a id="contribute"></a>

## 🤝 Join the Fieldwork (11 Open Topics)

- **5 Open PRs**: [#1 Cross-Gen Compatibility & EFI](https://github.com/Audrey-cn/MacField/pull/1) · [#2 Laptop Panels & Backlight](https://github.com/Audrey-cn/MacField/pull/2) · [#3 Single & Multi-Display](https://github.com/Audrey-cn/MacField/pull/3) · [#10 Metal 3 Parity & Perf](https://github.com/Audrey-cn/MacField/pull/10) · [#11 Local AI Inference](https://github.com/Audrey-cn/MacField/pull/11)
- **6 Open Issues**: [#4 Hybrid Sched & Power](https://github.com/Audrey-cn/MacField/issues/4) · [#5 Hardware Codecs & NLE](https://github.com/Audrey-cn/MacField/issues/5) · [#6 Sleep & Wake](https://github.com/Audrey-cn/MacField/issues/6) · [#7 macOS Continuity](https://github.com/Audrey-cn/MacField/issues/7) · [#8 XeControl LAN Hub](https://github.com/Audrey-cn/MacField/issues/8) · [#9 ARM macOS 27 on Intel](https://github.com/Audrey-cn/MacField/issues/9)

[Report a game result](https://github.com/Audrey-cn/MacField/issues/new?template=game-compatibility.yml) · Use a game you already play. Include the rendering GPU, graphics API or translation layer and last working scene. Link an existing upstream report if available.

> **Contribution Recognition**: Merged PRs (here or upstream [WhateverXe](https://github.com/b00t0x/WhateverXe) / [llama.cpp](https://github.com/ggml-org/llama.cpp)), accepted issues, or verified field reports earn contributor status. **XeControl 2.52.1 and all existing features remain permanently free** ([Rules](CONTRIBUTING.md) · [Credits](THIRD_PARTY.md)).

---

<div align="center">

[Back to Top](#) · [Roadmap](TODO.md) · [Troubleshooting Playbook](docs/TROUBLESHOOTING-PLAYBOOK.md) · [Open Issue](https://github.com/Audrey-cn/MacField/issues/new/choose) · [Maintainer Audrey-cn](https://github.com/Audrey-cn)

</div>
