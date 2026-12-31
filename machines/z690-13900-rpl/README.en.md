# ASRock Z690-C/ac · Core i9-13900

[中文](README.md) · [OpenCore configuration](efi/EFI/OC/config.plist) · [WhateverXe patches](../../patches/whateverxe/README.md)

Use this sanitized template for offline review. Complete a private copy outside the repository and keep a bootable EFI backup. The recorded system ran macOS Tahoe 26.7.3 (25G342, Darwin 25.6.0) with 32 GiB DDR4 and Intel AX210. The public copy received offline checks only.

## Display and compatibility

- The earlier UHD 770 (8086:a780) and RX 6500 XT (1002:743f) appeared on two boots. Connecting motherboard HDMI before restart restored the desktop. The AMD side exposed only IONDRVFramebuffer. Discrete acceleration remains unverified for that card.
- On December 31, 2026 the UHD 770 and RX 5700 XT 8 GB (1002:731f) both reported Metal 3, with IntelAccelerator and AMDNavi10 respectively. Motherboard HDMI drove the primary display at 1920 × 1080 and 60 Hz. The shared Intel budget was 11776 MiB and AMD reported 8176 MiB of dedicated memory. Enumeration involved no dual-GPU rendering or encoding.
- On December 29, HDMI reconnection exposed a Tile-X scanout mismatch during Intel takeover. Setting `AAPL,GfxYTile` to data `01000000` at `PciRoot(0x0)/Pci(0x2,0x0)` restored Tile-Y. Both directions produced clean images without new GPU restart reports. The template includes this property.
- The tested dual-card setup also used `Booter.Quirks.ResizeAppleGpuBars=0` and `AAPL,aux-power-connected` data `01000000` on the AMD endpoint. The template retains `-1` and omits that AMD property. If 8 GB ReBAR causes BAR0 loss or a stalled Apple logo, verify firmware and PCI routing before comparing these settings in a private copy.
- [Earlier UHD 770 tests](../../tools/Metal3Bridge/) covered Blender 4.2.5, Godot 4.3, Qwen inference, Chrome WebGL2/WebGPU and local AVPlayer playback. Some graphics tests required the separate Metal3Bridge. Safari graphics, sustained use, repeated sleep cycles and automatic GPU switching remain open. Hardware media experiments are paused.

## Private copy

1. Supply BOOTx64.efi, OpenCore.efi and the listed UEFI drivers from a matching OpenCorePkg release. This copy uses the built-in picker and omits extra boot entries and tools. Supply your own MacPro7,1 SystemSerialNumber, MLB, SystemUUID and ROM. Review the reduced CSR protections and disabled SecureBootModel before use.
2. Supply local extensions listed under Kernel/Add. Load Lilu before WhateverXe and keep WhateverGreen and CpuTopologyRebuild disabled. Both AMFIAnchor entries are disabled and private signing material is excluded. Use your own trusted configuration. The Tahoe Wi-Fi and Bluetooth comments refer to 25G450. Check compatibility with 25G342 separately. The template uses `alcid=11` and the tested front headset and microphone used 12.
3. The [ACPI tables](efi/EFI/OC/ACPI/) cover AWAC, EC/USBX, PLUG, wake fixes and [XHCI sleep](acpi-src/SSDT-XHCI-S3D.dsl). Check your DSDT paths and both _PRW patches. The PEG0 NVMe hiding table is disabled and the associated class override is removed. Run matching ocvalidate on the private copy before testing from separate media.

## Local build

Run from this directory with Xcode, Python 3 and local clones of WhateverXe, MacKernelSDK and Lilu containing the commits in the [manifest](../../patches/whateverxe/z690.json). Supply legally obtained tgl_huc.bin and tgl_guc_70.bin locally. Use a new private output path outside all Git working trees.

```sh
python3 -B scripts/verify-z690.py
python3 -B scripts/build-z690.py --whateverxe "$WEX_REPO" --sdk "$MACKERNELSDK_REPO" \
  --lilu "$LILU_REPO" --firmware "$FIRMWARE_DIR" --out "$PRIVATE_BUILD"
python3 -B scripts/verify-z690.py --kext "$PRIVATE_BUILD/source/build/WhateverXe.kext"
```

The build uses the reference patch and four companion headers. The first check validates source digests, load order and boot arguments. The final check compares the local driver with the reference build, allowing LC_UUID differences. Keep firmware, generated headers, compiled bundles, signing material and raw test records private.
