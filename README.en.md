<p align="center">
  <img src="docs/media/hero-en.png" width="100%" alt="MacField · Intel hardware compatibility and macOS development">
</p>

<p align="center">
  <a href="README.md">简体中文</a>　 ·　 <a href="#start">Start here</a>　 ·　 <a href="#agent">For agents</a>　 ·　 <a href="#work">Engineering results</a>　 ·　 <a href="#metal3">Metal 3</a>　 ·　 <a href="#open">Open problems</a>　 ·　 <a href="#contribute">Contribute</a>　 ·　 <a href="#tool">Companion</a>
</p>

**MacField is a Hackintosh hardware compatibility project.** We develop and test **macOS 26 Tahoe on Intel PCs**, from OpenCore startup through [Metal 3 graphics and local inference](#metal3), hybrid CPU scheduling, power limits, displays and sleep. Each machine has a record of what we tried, what failed and how we got back to a working setup. We keep macOS 15 as a historical comparison.

Use it to assess a build, diagnose a regression or share a hardware fix. **You can start even if your PC cannot reach the desktop.** The guides and offline EFI checks work without installing an app.

<a id="start"></a>

## Start with the problem in front of you

| Where you are | First step | Resources |
| --- | --- | --- |
| Choosing hardware | Match the CPU, GPUs, ports and OS build. Check boot, acceleration and wake separately. | [Tested systems](docs/CASES.md) · [Field guide](docs/REPRODUCE-FROM-SCRATCH.md) |
| Reviewing an EFI | Keep the working original and a bootable recovery device. Check files, driver dependencies, ACPI and kernel ranges on a copy. | [EFI checks](docs/EFI-MANAGER.md) · [Rollback](docs/EFI-ROLLBACK.md) |
| Stuck during boot | Note the last visible screen, elapsed time and most recent change. Run the checks on another computer. | [Boot stages](docs/TROUBLESHOOTING-PLAYBOOK.md) · [Dual GPU issues](docs/DUAL-GPU.md) |
| At the desktop | Check the display, input, audio, networking and wake. Change one thing and repeat the same observation. | [Displays](docs/XE-DISPLAY-MODES.md) · [Wake](docs/WAKE-AUDIT.md) · [Optional diagnostics](#tool) |

**Try an offline check.** Download and extract [the source](https://github.com/Audrey-cn/MacField/archive/refs/heads/main.zip). Run these commands in the directory containing `scripts` with Python 3.9 or later. Most field notes and CLI messages are in Chinese.

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
```

The first lists coverage and gaps by CPU generation. The second is for a display that goes black during graphics handoff. It tells you what to check, when to stop and how to verify recovery. If the OpenCore menu never appeared, use `--boot-stage picker` instead. [All stages and EFI examples](docs/REPRODUCE-FROM-SCRATCH.md)

<a id="agent"></a>

## Working with an agent

Point the agent at this repository and fill in whatever you know.

> Read [AGENTS.md](AGENTS.md) first. My board or laptop is [model], with [CPU and GPUs], connected via [display port], running [OS build]. I changed [one thing] and now see [last screen or symptom]. Use MacField in read-only mode. Link the closest hardware case and identify any differences. Give me one reversible check, when to stop, how to undo it and what success should look like. Label missing evidence as unknown.

<details>
<summary>How to examine a sample configuration and cite evidence</summary>

```sh
python3 -B scripts/macfield.py --matrix --json
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0 --json
```

In the SV9 sample, `template-identity` flags placeholder values. `bootSource=unverified` means the boot partition is still unknown. A plist covers settings only. Pass a complete EFI copy to check files.

Consult [machine notes](machines/) and [driver patches](patches/whateverxe/), then follow the `routes` returned by [the CLI](scripts/macfield.py). Keep full reports and EFIs local. Share only [redacted excerpts](CONTRIBUTING.md).

</details>

<a id="work"></a>

## Where we built on community work

### A desktop Raptor Lake iGPU on bare metal, with two independent displays

[WhateverXe upstream](https://github.com/b00t0x/WhateverXe#tested-on-hardware) lists hardware tests for desktop Alder Lake UHD 770. A [Raptor Lake community report](https://github.com/b00t0x/WhateverXe/issues/82) used GPU passthrough and left bare-metal boot untested in the original report. On a **physical Z690 and Core i9-13900**, we connected one display to the UHD 770 and another to a Radeon RX 5700 XT.

| What we saw | What changed |
| --- | --- |
| A striped desktop with a sharp pointer | That clue led to a memory layout mismatch in Intel scanout. Correcting it restored a clear picture when switching HDMI ports in either direction. [Diagnosis](docs/DUAL-GPU.md) |
| 56 modes on the second display, none at 2× | With model-specific modes, **2560×1440** and **1920×1200** both ran at native 2× scaling. Changing either left the other alone. Both persisted after quitting. [Measurements](docs/XE-DISPLAY-MODES.md#dual) |
| One keyboard and pointer across two computers | Apple’s [Universal Control](https://support.apple.com/en-us/102459) spanned both desktop displays and the M1 Max’s own desktop. It reconnected during a separate sharing session. [Field notes](docs/CASES.md#continuity) |

<a id="metal3"></a>

### How far can the UHD 770 take Metal 3?

**Does the same shader produce the same result on a Hackintosh and an M1 Max?** We gave native Metal Shading Language (MSL) 3.2 on the M1 Max and translated MSL 3.0 on Intel the same input. All 384 differing bytes came from a group sum. The M1 added 32 contributions per group and Intel added eight in this kernel. We kept both original captures and ran a separate native M1 control with eight contributors. **All 5,920 bytes matched Intel.** [Compare the captures](tools/Metal3Bridge/README.md#native)

[![Of 5,920 bytes, 5,536 matched at full width and all 5,920 matched with eight contributors per group.](docs/media/shader-en.png)](tools/Metal3Bridge/README.md#native)

| Workload | What ran on the Core i9-13900’s integrated GPU |
| --- | --- |
| [Blender 4.2.5 · EEVEE Next](tools/Metal3Bridge/README.md#blender) | A material compiler fix let **all 70 pipelines** compile and the scene render. A trace then revealed 192 shadow dispatches with smaller threadgroups than requested. All 192 used the full 32×32 groups after a second fix. |
| [Godot 4.3 · 3D scene](tools/Metal3Bridge/README.md#apps) | Fixes to compute pipeline creation and Metal 3.1 dynamic vertex strides let Mobile and Forward+ render the scene. Each path reproduced its own output byte for byte across two launches. |
| [llama.cpp · Qwen2.5 0.5B](#inference) | Metal offloaded **25/25 layers**. Two prompts matched an independent floating-point reference on **24/24 and 128/128** generated token IDs. The default CPU path diverged. |

**When does it get faster?** Moving from CCS compression disabled to the driver default increased effective throughput **61.0%** for a gradient and reduced it **4.6%** for noise. All 24 texture copies passed byte checks. Each condition had two runs. These rates describe the copy workload alone. [Measurements and method](tools/Metal3Bridge/README.md#textures)

[![UHD 770 copying 4096×4096 textures. Gradient rose from 34.56 to 55.65 GB/s. Noise fell from 35.90 to 34.26 GB/s.](docs/media/metal-en.png)](tools/Metal3Bridge/evidence/textures.csv)

<a id="inference"></a>

### Which processor was faster for local inference?

**The CPU generated text faster in this run.** We used Qwen2.5-0.5B-Instruct Q4_K_M with eight CPU threads, 14 input tokens and 127 timed decode evaluations. The backends produced different text in this paired run.

| llama.cpp path | Prompt · tokens/s | Decode · tokens/s |
| --- | ---: | ---: |
| Core i9-13900 · CPU | 135.66 | **72.01** |
| UHD 770 · full Metal offload | 56.72 | **30.18** |

An earlier `llama-bench pp512` summary recorded **438.67 tokens/s** for processing 512 input tokens. The original model and per-run timings are unverified. [Timing, numerical checks and upstream report](tools/Metal3Bridge/README.md#inference)

These experiments used a Z690 on macOS 26. Some required dedicated adapters beyond the XeControl Beta install. [Public source, reproducible checks and open questions](tools/Metal3Bridge/)

### Eight performance cores and sixteen efficiency cores

[CpuTopologyRebuild](https://github.com/b00t0x/CpuTopologyRebuild) changes how macOS sees CPU topology. Our [scheduling patch](patches/whateverxe/kern_hfi_sched.hpp) uses Intel hardware feedback and thread priority to recommend idle cores. We recorded all 32 logical CPUs while pressing arrow keys. During those intervals P-cores were **62.4%** busy and E-cores **0.53%** busy. Measuring a speedup would require a controlled comparison.

[![At 45, 105 and 165 W limits, the i9 drew 44.95, 99.67 and 100.23 W. The UHD 770 shared budget was 11.5 GiB on a 32 GiB system.](docs/media/readings-en.png)](docs/HFI-REVIEW.md#power)

- **Power limits in watts.** Beyond the choices in [macOS power modes](https://support.apple.com/en-us/101613), the matching driver exposes both sustained and short-term limits. The 45 W setting yielded **44.95 W** under a 32-thread workload. Raising the ceiling from 105 W to 165 W changed draw by just 0.56 W. [Test method](docs/HFI-REVIEW.md#power)
- **Sharing RAM with the iGPU.** With 32 GiB installed, the UHD 770 shared budget and Metal recommended working set both read **11.5 GiB**. Radeon memory is separate. In an offscreen **43,200-frame** test between two processes, each saw **zero net growth** in Metal allocations over the final quarter. [Budget and reclamation](docs/VRAM-PRESSURE.md)

### Two lessons from Panasonic laptops

- **CF-SV1 mini PC conversion.** The firmware handoff was waiting on a panel we had removed. Skipping about 630 timeouts cut USB-C boot time **from 38 to 16 seconds**. [Upstream](https://github.com/b00t0x/WhateverXe) now has a general option for physically absent panels. [This board](machines/cf-sv1-tgl/README.en.md) also needed separate work on USB-C link loss after reboot and onboard HDMI.
- **CF-SV9 laptop.** Two builds of a microphone driver had the same version number. Only one picked up speech after wake. AirDrop worked on the same account and network. In one verified sleep, charge fell **4.1% in 14 hours** and wake took **2.47 seconds**. [macOS 15 comparison](machines/cf-sv9-icl/README.en.md)

These results apply to the documented hardware, OS builds and wiring. [Credits and upstream projects](THIRD_PARTY.md)

<a id="open"></a>

## Hardware files and open problems

| Platform | Available here | Remaining blocker |
| --- | --- | --- |
| [Z690 · 13900](machines/z690-13900-rpl/README.en.md) | [Source, patches](patches/whateverxe/) and configuration templates. RX 5700 XT and RX 6500 XT results are separate. | A debug sharing test coincided with UHD 770 resets. The cause is unresolved. Sending and media tests remain paused on this system. Receiving is available. [Do not reproduce the reset](docs/CASES.md#z690-hold). |
| [CF-SV1 · 11th gen](machines/cf-sv1-tgl/README.en.md) | USB-C and HDMI each drove 1920×1200. [Two EFI variants](machines/cf-sv1-tgl/RELEASES.md). | HDMI-only shutdown can lock the controller. Forced S3 wake failed. The [CF-FV1 internal display](docs/CASES.md) remains dark in a community report. |
| [CF-SV9 · 10th gen](machines/cf-sv9-icl/README.en.md) | [Sonoma and Sequoia](machines/cf-sv9-icl/RELEASES.md), touchpad and built-in digital mic notes. | macOS 15 HiDPI flicker and occasional borders after wake remain open. Collect naturally occurring cases only. |
| [Next · ARM macOS 27](TODO.md) | An emulated x86 host reached `launchd`. A separate ARM host showed input feedback at login. | We still need a real Intel host to verify userspace startup, sustained display updates, keyboard and pointer input, and data surviving a reboot. |

Check the board, panel and OS version before using [redacted EFI files](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231). Templates contain identity placeholders. Keep your working EFI intact.

<a id="contribute"></a>

## One observation from your hardware can help

Reply to the relevant PR with a **redacted observation you already have**. Include the model, OS build, connection, result and anything you couldn't test. No code, boot changes or crash reproduction needed.

| Hardware | Missing evidence | Join the discussion |
| --- | --- | --- |
| 12th or 14th generation Intel | How far did it boot? Which GPU and port produced a picture? | [#1 · CPU generation coverage](https://github.com/Audrey-cn/MacField/pull/1) |
| Panasonic laptop with a built-in panel | Did it go dark in firmware, OpenCore or macOS? What did the external display show? | [#2 · Internal displays](https://github.com/Audrey-cn/MacField/pull/2) |
| A dock and multiple displays | Compare detected and visible screens, direct and via the dock. | [#3 · Dock comparisons](https://github.com/Audrey-cn/MacField/pull/3) |

Independent tests that fill a verified gap, reproduced and accepted issues, and merged PRs here or upstream earn contribution credit. If a separate premium module ships, qualifying contributors can receive a personal offline license for the corresponding major version. [Contribution policy](CONTRIBUTING.md) · [Report another case](https://github.com/Audrey-cn/MacField/issues/new/choose)

<a id="tool"></a>

## Once you reach the desktop, when would you install XeControl?

Install **XeControl** on the target if you want to check which drivers loaded or compare devices before and after wake. This optional companion grew out of our MacField development work. You can skip it when reading hardware notes, reviewing patches or checking an offline EFI.

[Download XeControl Beta 1](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1) · [Installation and verification](tools/XeControl/BETA.md) · [Source](tools/XeControl/) · [System overview](docs/media/overview-en.png)

1. On the target, choose **Overview → Run checkup → Checkup results → Export report → Save diagnostic ZIP**. The default filename is `XeControl-Diagnostics.zip`.
2. Run the first command from the repository root with the actual path. Use the second if you also have a backup of the EFI.

```sh
python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip
python3 -B scripts/macfield.py --report XeControl-Diagnostics.zip --efi ./backup/EFI
```

3. If a device goes missing after wake, keep snapshots from before, during and after the problem on the same machine and OS build. Compare them, then check the physical keyboard, microphone and picture yourself.

```sh
python3 -B scripts/macfield.py --before before.zip --report fault.zip --recheck restored.zip
```

Apple silicon reports are for comparison only. The app leaves your boot files untouched and does not install the experimental drivers above. All existing features are free without activation.

### Other everyday uses

**Borrow a nearby Mac as a second display while keeping separate Apple Accounts**

Open **XeControl → Device Hub** on both Macs on a trusted LAN. Each session starts with an invitation. Sharing begins once the other person accepts, with no shared Apple Account required. **Mirror** a single window, a region or the main display. **Extend** to drag your own windows onto the other Mac.

![XeControl Device Hub showing a MacBook Air, a Mac mini and an HDMI display with Extend selected](docs/media/connectivity-en.png)

<p align="center"><sub>Native UI with sample devices. Wired HDMI displays get their own cards. Choose audio output under Sound.</sub></p>

[AirPlay Receiver](https://support.apple.com/en-us/108046) can also admit others on the same network. Here’s what XeControl puts together in one session.

- **For a quick demo**, share one window. Close it to stop sharing. The viewer can use picture-in-picture or swipe between a full-screen Space and their own desktop.
- **For different aspect ratios**, stretch to fill the display while keeping every edge visible.
- **Choose where sound plays.** Compatible sessions can play audio locally, remotely or on both Macs. Region captures include notifications. Window and region sharing keep audio local.
- **When Wi-Fi slows down**, the sender retains the latest frame waiting to be encoded. Sustained congestion steps the frame rate cap from 60 to 30 to 20 fps. It climbs back as queues clear. [Pacing code](tools/XeControl/LanVideoPacing.swift)

<details>
<summary>How much lag? See the two-way SV9 and M1 Max measurements</summary>

| Measurement | Direction | Median | 95th percentile |
| --- | --- | ---: | ---: |
| Extended desktop, capture to receiver queue | SV9 → M1 Max | 56.42 ms | 185.54 ms |
| Absolute audio/video offset | SV9 → M1 Max | 10.78 ms | 18.06 ms |
| Absolute audio/video offset | M1 Max → SV9 | 13.46 ms | 27.96 ms |

The first row covers 623 seconds of real desktop extension. The other two come from a separate sync test with 30 paired events each way. These software timestamps exclude physical display and speaker response. We still welcome a field test with two different Apple Accounts. [Builds, independent sampling and limits](docs/CASES.md#lan)

</details>

**One dim display, two different causes**

On the 13900, the backlight was at **100%**, but contrast was **zero**. Raising contrast alone to 50 restored a bright picture. On the M1 Max over USB-C, a software RGB curve had cut white output to **9.77%**. In a controlled replay, XeControl restored it to 100% in about six seconds, leaving the built-in display alone. [How we told the two apart](docs/XE-DISPLAY-MODES.md#dim)

[![XeControl showing display settings, resolution, HiDPI, brightness and refresh rate for two displays](docs/media/graphics-en.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>Native XeControl views with example devices and scenes　 ·　 <a href="docs/media/overview-en.png">System overview</a>　 ·　 <a href="docs/XE-DISPLAY-MODES.md">Display guide</a></sub></p>

[Displays in System Settings](https://support.apple.com/en-us/guide/mac-help/mh40768/mac) lets you arrange, mirror and change resolution. XeControl’s brightness shortcuts can also follow the [pointer or frontmost window](tools/XeControl/DisplayHotKeys.swift). At a different desk, preview a saved display arrangement and its modes together. If you don’t confirm within 15 seconds, the previous setup returns.

<details>
<summary>See the saved Desk and Reading scenes</summary>

![Wide XeControl window with display controls and saved scenes side by side](docs/media/scenes-en.png)

[How scenes are saved and restored](tools/XeControl/DisplayScenes.swift)

</details>

<details>
<summary>The performance panel and five states of the menu bar icon</summary>

<p align="center">
  <img src="docs/media/metrics-en.gif" width="48%" alt="Native CPU, GPU, memory and network charts updating from sample readings">
  &nbsp;
  <img src="docs/media/status-en.gif" width="48%" alt="The slider mark changes for incoming invitations, paused sampling, recording and keeping the display awake">
</p>

The native panel on the left plots a rolling 60-second window using sample data. On the right, the enlarged slider shows how one menu bar icon signals an invitation, paused sampling, recording or a display kept awake.

</details>

---

[Back to start](#start) · [Roadmap](TODO.md) · [Report a problem](https://github.com/Audrey-cn/MacField/issues/new/choose) · [Contribute](CONTRIBUTING.md) · [Audrey-cn](https://github.com/Audrey-cn)
