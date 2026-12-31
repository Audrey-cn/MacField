# Panasonic CF-SV1 · Tiger Lake

[简体中文](README.md) · [Releases](RELEASES.md) · [WhateverXe patch](../../patches/whateverxe/whateverxe-sv1-v1.0.patch)

Phase one tested macOS Tahoe 26.7.3 (25G342) on a CF-SV1 motherboard converted into a mini PC without an internal display. It has an i5-1135G7, 16 GB LPDDR4X-4267 and Iris Xe G7 with 80 EUs (8086:9a49). XCPM frequency scaling worked and the GPU reported 1536 MB of dynamic memory. Phase two will investigate ARM macOS 27 on an Intel host. This machine has yet to run that test.

## Choose a display path

Each output was tested at 1920×1200 @ 59 Hz with RGB 4:4:4 and Metal 2 using OpenCore 1.0.8, Lilu 1.7.2, patched WhateverXe 0.8.5 and WhateverXe-Graphics 0.4.5.

- The [Type-C template](efi/v0.9-template/config.plist) uses DDI3 DP Alt Mode with hot-plug support. The two-lane HBR link previously dropped on roughly half of reboots. Matching four DKL PLL registers to GOP settings yielded three consecutive successful warm reboots. On this board, `-sv1-no-edp` skips about 630 AUX timeouts on absent DDI0, cutting boot time from 38 to 16 seconds. Avoid this flag on machines with an internal panel.
- The [HDMI template](efi/v1.0-template/config.plist) retains Type-C and adds `-sv1-ddi5-hdmi` for onboard DDI5/TC3 (VBT 0x60d2). The driver reads 256 bytes of EDID over GMBUS pin 11, enables DKL PHY and TMDS, and filters EDID for RGB output. The v1.0.2 changes release FIA resources on restart. When GOP handoff skipped LightUpTMDS, a single display sleep and wake reduced time to picture from 58.7 to 25.2 seconds.

**Shutdown warning** — Entering S5 with HDMI as the sole display locked up the Panasonic EC. Use display sleep for idle periods and disconnect HDMI before shutdown. Display wake was quick and the network stayed connected. FACP bit 21 is set and the DSDT lacks `_S3`. An injected SSDT-S3 produced EFI wake failure 0x1f, so system sleep was disabled. FairPlay streaming DRM remains unavailable.

## Prepare a local EFI

1. Keep a bootable EFI backup and recovery media. Choose a template for a local OpenCore 1.0.8 copy. Generate a unique serial number, MLB and UUID for MacBookPro16,2 with GenSMBIOS. Replace all four placeholders in `PlatformInfo → Generic` using these values and a local six-byte ROM value.
2. Compile the four DSL files from [Type-C ACPI](efi/v0.9-template/ACPI/) or [HDMI ACPI](efi/v1.0-template/ACPI/) with iasl. Place the AML files in `EFI/OC/ACPI` as specified by `ACPI → Add`. Supply kexts in `Kernel → Add` order with Lilu first. **Never enable WhateverGreen and WhateverXe together.**
3. Review the firmware and boot settings. The templates use Comet Lake CPUID, `AAPL,GfxYTile`, `framebuffer-stolenmem` and `-igfxdvmt` (60 MB DVMT). Panasonic Aptio V LoadImage interferes with GetMemoryMap, so both DisableSecurityPolicy and ProtectUefiServices are enabled. The templates disable SecureBootModel and adjust SIP. Check the copy with matching ocvalidate before testing.

## Peripherals and references

- AX201 Wi-Fi used AirportItlwm-Tahoe v2.4.0-alpha. Bluetooth (8087:0026) used IntelBTPatcher 2.5.0, IntelBluetoothFirmware 2.4.0 and BlueToolFixup 2.7.2. I219-V used IntelMausi 1.0.8.
- VoodooHDA_BL 3.7.1 supported both 3.5 mm headphones and microphone on ALC295 (8086:a0c8). TRIM was enabled on the Lexar 500 GB NVMe. NVMeFix caused a kernel panic and was disabled.
- Driver notes [HBR PLL](docs/upstream/pr-01-tgl-dkl-pll-hbr-4reg.md) · [DDI0 AUX](docs/upstream/pr-02-tgl-ddi0-aux-fast-fail.md) · [HDMI wiring before the fix](docs/upstream/issue-03-sv1-ddi5-tc3-hdmi.md).
- The [Bluetooth builder](scripts/build-intelbtpatcher.py) requires IntelBluetoothFirmware source, MacKernelSDK, the Lilu SDK and Xcode command line tools. The [Panasonic IFR extractor](scripts/extract-panasonic-bios-ifr.py) uses an official BIOS update package, bsdtar and IFRExtractor-RS for offline analysis. Both support `--help`. The [historical display service script](scripts/install-hdmi-boot-kick.sh.txt) is provided as text for review. Its original logic changes system services and triggers display sleep.
- Earlier configurations [v0.6 Type-C](efi/v0.6-typec-working/config.plist) · [v0.7 Bluetooth and audio](efi/v0.7-full-bt-audio/config.plist) · [v0.8 PLL fix](efi/v0.8-dklpll-fixed/config.plist) · [v0.9 Wi-Fi and faster boot](efi/v0.9-native-wifi-fastboot/config.plist).
