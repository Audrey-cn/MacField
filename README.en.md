<p align="center">
  <img src="docs/media/hero-en.png" width="100%" alt="MacField · XeControl and macOS hardware diagnostics on Intel">
</p>

<p align="center">
  <a href="README.md">简体中文</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1"><b>Download XeControl Beta 1</b></a>　 ·　 <a href="tools/XeControl/BETA.md">Testing guide</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231"><b>Download EFI</b></a>　 ·　 <a href="docs/CASES.md">Tested hardware</a>　 ·　 <a href="docs/TROUBLESHOOTING-PLAYBOOK.md">Troubleshooting</a>
</p>

## macOS boots on a PC. What happens next?

**Which of the 24 cores handle everyday work? Can two GPUs each drive a HiDPI display? Can the Mac next to you become a second screen?**

We typed on a **Core i9-13900** while recording activity across all 32 logical CPUs. We plugged one display into the **UHD 770** and another into a **Radeon RX 5700 XT**, then changed each resolution to see if the other would jump. We also put a Panasonic SV9 and an **M1 Max** on the same desk and used each as a second screen for the other.

**MacField** collects the EFI configurations, driver patches and field notes behind these results. **[XeControl](tools/XeControl/)** is the free Mac app for monitoring hardware, managing displays and connecting nearby Macs. Intel and Apple silicon builds are available. Installing the app leaves your EFI and drivers untouched.

[Mac features](#mac)　·　[CPU, power and shared memory](#silicon)　·　[LAN sharing and latency](#sharing)　·　[Displays](#screens)　·　[EFI diagnostics](#repair)

[![At 45, 105 and 165 W limits, the i9 drew 44.95, 99.67 and 100.23 W. The UHD 770 shared budget was 11.5 GiB on a 32 GiB system.](docs/media/readings-en.png)](docs/HFI-REVIEW.md#power)

<a id="mac"></a>

## Getting everyday Mac features working on a Hackintosh

| Goal | What got in the way | What worked on the test machine |
| --- | --- | --- |
| **HiDPI on both displays** | macOS listed 56 modes on the second display. None ran at 2×. | With model-specific modes installed, **2560×1440** and **1920×1200** both ran at 2×. Changing either left the other alone. Both settings survived quitting the app. [Display tests](docs/XE-DISPLAY-MODES.md#dual) |
| **Use either GPU’s HDMI port** | On the motherboard port the desktop broke into stripes, yet the pointer stayed sharp. | That clue led to a memory layout mismatch in Intel scanout. Correcting it gave a clear picture when moving the cable in either direction. [Diagnosis](docs/DUAL-GPU.md) |
| **Turn a laptop board into a mini PC** | The modified SV1 kept waiting for an internal display that was no longer there. | Skipping about 630 timeouts on this panel-less board cut USB-C boot time **from 38 to 16 seconds**. USB-C and HDMI each drove 1920×1200. [SV1 shutdown caveat](machines/cf-sv1-tgl/README.en.md) |
| **One keyboard and pointer, two computers** | The pointer needed to cross two desktop displays and reach the M1 Max’s own desktop. | Apple’s [Universal Control](https://support.apple.com/en-us/102459) worked and reconnected on the 13900 and M1 Max, even during a separate XeControl session. [Field notes](docs/CASES.md#continuity) |
| **Close the lid and pick up where you left off** | The SV9 sometimes only blanked its screen. Its built-in mic could appear in Settings yet stay silent. | In one verified sleep, battery charge fell **4.1% in 14 hours** and wake took **2.47 s**. In a separate wake test, speech moved the input meter. AirDrop worked on the same account and network. [SV9 limits](machines/cf-sv9-icl/README.en.md) |

## What you can control beyond System Settings

<a id="silicon"></a>

### 01　Set a CPU power ceiling and see how much memory the iGPU can share

Apple’s [power modes](https://support.apple.com/en-us/101613) trade energy use against performance on supported Macs. On our Z690 with the matching driver, XeControl also lets you **set a watt limit and read back actual CPU package power**.

**Why did the 165 W setting draw only 100 W?** A limit gives the workload room to grow. Moving from 105 W to 165 W changed measured draw by just 0.56 W in this 32-thread test. The Quiet preset brought the same workload down to **44.95 W**. [How we measured it](docs/HFI-REVIEW.md#power)

**Eight performance cores, sixteen efficiency cores. Who gets the work?** The driver uses thread priority and hardware feedback to prefer idle cores of the appropriate type. During keyboard input, P-cores were **62.4%** busy and E-cores **0.53%** busy across the system. Measuring a speedup would require a controlled comparison. [Scheduling and measurements](docs/HFI-REVIEW.md)

**How much RAM can the GPU borrow?** On a 32 GiB machine, the UHD 770 shared budget and Metal’s recommended working set both read **11.5 GiB**. The iGPU draws on RAM as needed. Radeon memory is separate. In an offscreen **43,200-frame** test between two processes, each process saw **zero net growth** in Metal allocations over the final quarter. [Budget calculation and reclamation tests](docs/VRAM-PRESSURE.md)

> **A Blender test beyond the desktop.** The UHD 770 could display macOS, yet Blender 4.2.5 stalled while compiling materials. We traced it to texture atomics and used a dedicated adapter to select EEVEE Next’s built-in buffer fallback. All **59 compute and 11 render pipelines** in the scene compiled and produced an image. This experiment runs separately from XeControl Beta. [Scope](docs/CASES.md#blender)

<a id="sharing"></a>

### 02　Borrow a nearby Mac as a second screen, keep your own Apple Account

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

> **Z690 owners**　A debug sharing test triggered a UHD 770 reset investigation. Sending remains paused on our machine. Receiving is still available. Please do not try to reproduce the reset. [Incident notes](docs/CASES.md#z690-hold)

<a id="screens"></a>

### 03　One portable display went dim twice, for two different reasons

On the 13900, the backlight was at **100%**, but contrast was **zero**. Raising contrast alone to 50 restored a bright picture. On the M1 Max over USB-C, a software RGB curve had cut white output to **9.77%**. In a controlled replay, XeControl restored it to 100% in about six seconds, leaving the built-in display alone. [How we told the two apart](docs/XE-DISPLAY-MODES.md#dim)

[![XeControl showing display settings, resolution, HiDPI, brightness and refresh rate for two displays](docs/media/graphics-en.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>Native XeControl views with example devices and scenes　 ·　 <a href="docs/media/overview-en.png">System overview</a>　 ·　 <a href="docs/XE-DISPLAY-MODES.md">Display guide</a></sub></p>

[Displays in System Settings](https://support.apple.com/en-us/guide/mac-help/mh40768/mac) lets you arrange, mirror and change resolution. XeControl’s brightness shortcuts can also follow the [pointer or frontmost window](tools/XeControl/DisplayHotKeys.swift). At a different desk, preview a saved display arrangement and its modes together. If you don’t confirm within 15 seconds, the previous setup returns.

<details>
<summary>See the saved Desk and Reading scenes</summary>

![Wide XeControl window with display controls and saved scenes side by side](docs/media/scenes-en.png)

[How scenes are saved and restored](tools/XeControl/DisplayScenes.swift)

</details>

<a id="repair"></a>

### 04　A device disappeared after an EFI update

On the SV9, two builds of a mic driver shared a version number. Only one picked up speech. Compare EFI copies in XeControl, then use MacField to check the candidate against the report. Look for missing files and OS version filters, and verify which EFI actually booted.

| Symptom | First check |
| --- | --- |
| No desktop | Use Python 3 on a second machine and start from the [last visible boot stage](docs/TROUBLESHOOTING-PLAYBOOK.md). |
| Desktop shrinks into a corner after wake | Check the [system wake record](docs/WAKE-AUDIT.md), logical resolution, rendered pixels and visible panel edges. |
| A device disappears after an EFI update | [Back up the working EFI](docs/EFI-ROLLBACK.md). Review ACPI, USB mapping, dependencies and [loaded driver versions](docs/EFI-MANAGER.md). |

Run these commands from the repository root. Only the third needs your own files. Most field notes and CLI output are in Chinese.

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
python3 -B scripts/macfield.py --report report.zip --efi ./backup/EFI
```

<details>
<summary>Try the SV9 example without a diagnostic report</summary>

```sh
python3 -B scripts/macfield.py --efi machines/cf-sv9-icl/efi/EFI/OC/config.plist --darwin 24.6.0
```

Look for `template-identity`. The template still uses identity placeholders. A single plist is sufficient to inspect settings. Pass a complete EFI directory to check the referenced files as well. Neither check establishes which partition booted the machine.

The CLI only reads local files. See the [field guide](docs/REPRODUCE-FROM-SCRATCH.md) for the steps to reproduce and verify a recovery.

</details>

## A glance at the menu bar

<p align="center">
  <img src="docs/media/metrics-en.gif" width="48%" alt="Native CPU, GPU, memory and network charts updating from sample readings">
  &nbsp;
  <img src="docs/media/status-en.gif" width="48%" alt="The slider mark changes for incoming invitations, paused sampling, recording and keeping the display awake">
</p>

The native panel on the left plots a rolling 60-second window using sample data. On the right, the enlarged slider shows how one menu bar icon signals an invitation, paused sampling, recording or a display kept awake.

## Hardware

The baseline is **macOS 26 Tahoe on Intel**. macOS 15 is a historical comparison. Next we will investigate an ARM macOS 27 guest on an Intel host. A working desktop on that host [remains unverified](TODO.md).

| System | Evidence and limitations | Resources |
| --- | --- | --- |
| Panasonic CF-SV1 · Tiger Lake | Board without an internal panel. USB-C and HDMI were tested separately. HDMI-only shutdown can lock the controller. | [Guide](machines/cf-sv1-tgl/README.en.md) · [EFI variants](machines/cf-sv1-tgl/RELEASES.md) |
| Panasonic CF-SV9 · Comet Lake-U | Sonoma and Sequoia. Sleep, digital mic and touchpad observations. HiDPI flicker remains open. | [Guide](machines/cf-sv9-icl/README.en.md) · [EFI variants](machines/cf-sv9-icl/RELEASES.md) |
| Z690 · i9-13900 · UHD 770 | RX 5700 XT and RX 6500 XT results are separate. Source and templates only. Media and screen-sharing reset paths are on hold. | [Guide](machines/z690-13900-rpl/README.en.md) · [Patches](patches/whateverxe/) |

Device identities have been removed. Check your hardware and panel, retain bootable recovery media and keep your working EFI intact.

## Help cover the missing hardware

[Report a case](https://github.com/Audrey-cn/MacField/issues/new/choose) · [Open work](TODO.md) · [Licenses and upstream](THIRD_PARTY.md) · [Audrey-cn](https://github.com/Audrey-cn)

Have a 12th or 14th generation Intel system, a dock or two Macs using different Apple Accounts? A short issue or PR with your hardware, OS build, connections and result fills a gap in our test setup. All existing features remain free without activation. Independent tests can [qualify as contributions](CONTRIBUTING.md).
