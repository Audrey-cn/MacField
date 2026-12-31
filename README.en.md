<img src="tools/XeControl/Artwork/XeControl-A3.png" width="86" align="right" alt="XeControl">

# MacField

**Diagnose a Mac hardware problem and verify the fix.**

[简体中文](README.md) · [Tested hardware](docs/CASES.md) · [Troubleshooting](docs/TROUBLESHOOTING-PLAYBOOK.md) · [EFI downloads](https://github.com/Audrey-cn/MacField/releases/tag/efi-20261231) · [Contribute](CONTRIBUTING.md)

XeControl collects local evidence and manages hardware. MacField compares a report with an offline copy of your EFI, identifies the next thing to check and explains how to verify a recovery. Most detailed field notes and CLI messages are in Chinese.

The current baseline is **macOS 26 Tahoe on Intel**. macOS 15 serves as a historical comparison. The next [research goal](TODO.md) is an ARM macOS 27 guest on an Intel host. A working desktop on that host remains unverified.

## Where to start

- **No desktop** — Run the second command on another computer with Python 3. Start with the [last visible boot stage](docs/TROUBLESHOOTING-PLAYBOOK.md).
- **A device stopped working** — [Build XeControl](tools/XeControl/README.md) and export a compact report. Compare observations from the same machine before and after the fault.
- **Changing your boot configuration** — [Back up and verify your recovery path](docs/EFI-ROLLBACK.md) first. Check drivers, versions, ACPI and USB mapping on a copy.

Run from the root of this checkout. Only the last command needs your own files.

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --boot-stage graphics
python3 -B scripts/macfield.py --report report.zip --efi ./backup/EFI
```

The CLI reads local files. Pass a complete EFI directory for payload checks. A matching template cannot establish which partition actually booted your computer.

## Hardware

| System | Evidence and limitations | Resources |
| --- | --- | --- |
| Panasonic CF-SV1 · Tiger Lake | Board without an internal panel. USB-C and HDMI were tested separately. HDMI-only shutdown can lock the controller. | [Guide](machines/cf-sv1-tgl/README.en.md) · [EFI variants](machines/cf-sv1-tgl/RELEASES.md) |
| Panasonic CF-SV9 · Comet Lake-U | Sonoma and Sequoia. Sleep, digital mic and touchpad observations. HiDPI flicker remains open. | [Guide](machines/cf-sv9-icl/README.en.md) · [EFI variants](machines/cf-sv9-icl/RELEASES.md) |
| Z690 · i9-13900 · UHD 770 | RX 5700 XT and RX 6500 XT results are separate. Source and templates only. Media and screen-sharing reset paths are on hold. | [Guide](machines/z690-13900-rpl/README.en.md) · [Patches](patches/whateverxe/) |

Device identities have been removed. Check your hardware and panel, retain bootable recovery media and keep your working EFI intact.

[Report a case](https://github.com/Audrey-cn/MacField/issues/new/choose) · [Open work](TODO.md) · [Licenses and upstream](THIRD_PARTY.md) · [Audrey-cn](https://github.com/Audrey-cn)

This is the shared home for SV1, SV9, Z690 and XeControl issues and pull requests. Current public features require no activation.
