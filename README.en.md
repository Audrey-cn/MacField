<p align="center">
  <img src="docs/media/hero-en.png" width="100%" alt="MacField · XeControl and macOS hardware diagnostics on Intel">
</p>

<p align="center">
  <a href="README.md">简体中文</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1"><b>Download XeControl Beta 1</b></a>　 ·　 <a href="tools/XeControl/BETA.md">Testing guide</a>　 ·　 <a href="https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231"><b>Download EFI</b></a>　 ·　 <a href="docs/CASES.md">Tested hardware</a>　 ·　 <a href="docs/TROUBLESHOOTING-PLAYBOOK.md">Troubleshooting</a>
</p>

**Use another Mac as a second display**<br>
Open **Device Hub** in **XeControl** and choose a Mac on your local network. Select **Mirror** to share a window, a region or the main screen. Select **Extend** to move windows onto the other Mac. Sharing starts after the invitation is accepted.

![XeControl Device Hub showing a MacBook Air, a Mac mini and an HDMI display with Extend selected](docs/media/connectivity-en.png)

<p align="center"><sub>Native UI with sample devices. Switch a wired HDMI display between Mirror and Extend on its card. Choose audio output under Sound.</sub></p>

**Your external display went dim after wake. Did the brightness change, did the color profile switch, or did macOS lose track of the panel?**<br>
Inspect each display in **XeControl**, then use **MacField** to compare observations and verify a fix on the same hardware.

[![XeControl showing display settings, resolution, HiDPI, brightness and refresh rate for two displays](docs/media/graphics-en.png)](docs/XE-DISPLAY-MODES.md)

<p align="center"><sub>Native XeControl views with example devices and scenes　 ·　 <a href="docs/media/overview-en.png">System overview</a>　 ·　 <a href="docs/XE-DISPLAY-MODES.md">Display guide</a></sub></p>

<details>
<summary>See the saved Desk and Reading scenes</summary>

![Wide XeControl window with display controls and saved scenes side by side](docs/media/scenes-en.png)

Save a display arrangement and mode for each setup. Preview a scene before applying it. If you do not confirm within 15 seconds, the previous setup returns.

</details>

## A glance at the menu bar

<p align="center">
  <img src="docs/media/metrics-en.gif" width="48%" alt="Native CPU, GPU, memory and network charts updating from sample readings">
  &nbsp;
  <img src="docs/media/status-en.gif" width="48%" alt="The slider mark changes for incoming invitations, paused sampling, recording and keeping the display awake">
</p>

The native panel on the left plots a rolling 60-second window using sample data. On the right, the enlarged slider shows how one menu bar icon signals an invitation, paused sampling, recording or a display kept awake.

## Find a starting point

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

## Hardware

The baseline is **macOS 26 Tahoe on Intel**. macOS 15 is a historical comparison. Next we will investigate an ARM macOS 27 guest on an Intel host. A working desktop on that host [remains unverified](TODO.md).

| System | Evidence and limitations | Resources |
| --- | --- | --- |
| Panasonic CF-SV1 · Tiger Lake | Board without an internal panel. USB-C and HDMI were tested separately. HDMI-only shutdown can lock the controller. | [Guide](machines/cf-sv1-tgl/README.en.md) · [EFI variants](machines/cf-sv1-tgl/RELEASES.md) |
| Panasonic CF-SV9 · Comet Lake-U | Sonoma and Sequoia. Sleep, digital mic and touchpad observations. HiDPI flicker remains open. | [Guide](machines/cf-sv9-icl/README.en.md) · [EFI variants](machines/cf-sv9-icl/RELEASES.md) |
| Z690 · i9-13900 · UHD 770 | RX 5700 XT and RX 6500 XT results are separate. Source and templates only. Media and screen-sharing reset paths are on hold. | [Guide](machines/z690-13900-rpl/README.en.md) · [Patches](patches/whateverxe/) |

Device identities have been removed. Check your hardware and panel, retain bootable recovery media and keep your working EFI intact.

[Report a case](https://github.com/Audrey-cn/MacField/issues/new/choose) · [Open work](TODO.md) · [Licenses and upstream](THIRD_PARTY.md) · [Audrey-cn](https://github.com/Audrey-cn)

This is the shared home for SV1, SV9, Z690 and XeControl issues and pull requests. All existing features remain free without activation. Independent tests can [qualify as contributions](CONTRIBUTING.md).
