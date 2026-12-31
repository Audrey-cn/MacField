# Panasonic Let's Note CF-SV9 · Comet Lake-U

[简体中文](README.md) · [English](README.en.md)

MacField targets macOS 26 Tahoe in its first phase. CF-SV9 results below cover macOS 14.7.7 Sonoma and 15.6 Sequoia. Tahoe boot and device support remain unverified. The inherited folder name ends in `icl`. The i5-10310U is a Comet Lake-U processor.

[Recovery guide](docs/recovery.md) · [Engineering notes in Chinese](docs/engineering-notes.md) · [Research](research/README.md) · [Releases](RELEASES.md) · [OpenCore configuration](efi/EFI/OC/config.plist)

## Test hardware

| Component | Model / Spec | Hardware ID / Notes |
| :--- | :--- | :--- |
| **Model / BIOS** | Panasonic Let's Note `CF-SV9` (`CFSV9-2`) | BIOS `V2.00L16` |
| **CPU** | Intel Core i5-10310U | 10th Gen Comet Lake-U (4C/8T) |
| **iGPU / Display** | Intel UHD Graphics · 12.1" 1920×1200 (16:10) eDP | `8086:9b41` |
| **RAM / Storage** | 16 GB Onboard · 512 GB M.2 SATA SSD | — |
| **Audio / Built-in Mic** | Realtek ALC295 + Intel cAVS 1.8 SST DMIC | `0x10f78369` / `8086:02c8` |
| **Wi-Fi / Bluetooth** | Intel Wi-Fi 6 AX201 (CNVio2) | `8086:02f0` |
| **Ethernet** | Intel Ethernet Connection I219-LM | `8086:0d4e` |
| **Circular Touchpad** | Synaptics TM3562-003 (RMI4-over-I2C-HID) | `06CB:CDEA` (`UsagePage 0xFF00`) |
| **USB-C / TB3** | Intel JHL7540 Titan Ridge | `8086:15e7 / 15e8 / 15e9` |
| **SD Card Reader** | O2 Micro OZ777 | `1217:8520` |

## Historical results

- Sonoma used AirportItlwm 2.3.0. The later Sequoia 15.6 snapshot used AirportItlwm 2.4.0 with SIP enabled. IntelMausi 1.0.8 registered the wired interface. Bluetooth was enabled. AirDrop transfers worked on the same network and account. Offline peer transfers remain unverified.
- The physical GPU is `8086:9b41`. Sequoia reported `0x3ea5` with CFL framebuffer and KBL graphics drivers 23.0.7. A Metal 3 render returned all 16 expected pixels. The internal panel switched to 1680×1050 and reverted on timeout. USB-C DP worked with `igfxonln=1 igfxagdc=0`. HDMI sometimes needed a reconnect after wake.
- AppleALC 1.9.8 layout 28 drove the speakers. An IntelSSTDMIC build from `552b9a8` restored microphone input. A later Sequoia test showed live levels after wake, with an input temporarily disappearing. The driver version alone cannot distinguish this build from the silent 1.0.4 release.
- VoodooI2C 2.9.1 and VoodooRMI 1.4.3 handled the circular pad. The [JIS profile](extras/karabiner.json) maps F1–F3 to brightness and Mission Control. The hardware handles Fn+F4–F6 for volume.
- Historical S3 testing on 15.6 measured a 2.47 s lid wake and 4.1% battery loss over 14 hours. Later testing also observed a display-only sleep. Check the power LED and fan before relying on lid sleep.
- USB peripherals and camera worked. AppleSDXC attached to the reader. Physical SD transfers, Thunderbolt PCIe tunneling and VGA remain untested.

[LICENSE](licenses/sv9/LICENSE) · [LICENSE-MITNC](licenses/sv9/LICENSE-MITNC) · [LICENSES.md](licenses/sv9/LICENSES.md)

## 🙏 Credits

- [Acidanthera](https://github.com/acidanthera) (`OpenCorePkg`, `Lilu`, `VirtualSMC`, `WhateverGreen`, `AppleALC`, `IntelMausi`, `VoodooPS2`, `VoodooInput`)
- [qqaoshi888/IntelSSTDMIC](https://github.com/qqaoshi888/IntelSSTDMIC)
- [VoodooI2C](https://github.com/VoodooI2C/VoodooI2C) & [VoodooRMI](https://github.com/VoodooSMBus/VoodooRMI)
- [OpenIntelWireless](https://github.com/OpenIntelWireless) (`AirportItlwm`, `IntelBluetoothFirmware`)
- [1Revenger1/ECEnabler](https://github.com/1Revenger1/ECEnabler) & [USBToolBox](https://github.com/USBToolBox)
- [pqrs-org/Karabiner-Elements](https://github.com/pqrs-org/Karabiner-Elements)
