# XeControl · Beta 1 · 2.52.1 (139)

[实机反馈 / Hardware](https://github.com/Audrey-cn/MacField/issues/new?template=hardware-report.yml) · [显示器 / Display](https://github.com/Audrey-cn/MacField/issues/new?template=display-compatibility.yml) · [日常使用 / Everyday use](https://github.com/Audrey-cn/MacField/issues/new?template=xecontrol-use.yml)

## 从 GitHub 安装

1. 在[Beta 1 发行页](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1)下载与你的 Mac 匹配的 ZIP 和 `SHA256SUMS`。用“关于本机”确认芯片。Apple 芯片选 `arm64`，Intel 选 `x86_64`。
2. 在下载目录运行 `shasum -a 256 XeControl-2.52.1-build139-Beta1-arm64.zip`，Intel 请替换文件名末尾的架构。与 `SHA256SUMS` 同名行逐字比对。校验和用于检查文件是否一致，无法证明开发者身份。
3. 确认来源可信、校验一致后解压，单独放置 XeControl.app 并打开。此包仅有本地签名，无 Apple Developer ID 签名或公证。
4. 若提示无法验证开发者，且你了解风险并信任来源，可到「系统设置 → 隐私与安全性」为 XeControl 点「仍要打开」，再按系统提示确认。无需打开开发者模式或关闭系统防护。如提示恶意软件、损坏或校验不符，请停止安装。[Apple 说明](https://support.apple.com/zh-cn/102445)

## 先试你日常会做的事

从最新 main 源码构建的版本已把图形读回放进「本机概览 → 一键体检」。展开全部检查，查看 Metal 图形与读回结果。体检只用内置场景，验证滤镜、三处分割、前一张图和缓冲释放。自动刷新不会重新绘制。已发布的 Beta 1 下载包保持原样。

打开「本机概览」看设备识别是否准确。接了外屏，可以对照「图形与显示」里的型号、桌面尺寸、HiDPI 和刷新率。用过「多端互联」，欢迎记录两端芯片、哪台发送、图像和声音是否正常。一次观察就有用，无需改 EFI、重启或给应用额外权限。

- **版本**　目标系统为 macOS 14 及以上。Beta 与日用版使用不同的偏好和预览恢复记录。请单独放置，避免覆盖原 App 或同时运行两份。
- **分发**　使用[公开源码](https://github.com/Audrey-cn/MacField/tree/main/tools/XeControl)构建。包内没有私有更新器、实验性媒体助手、CCS 库或 EFI。
- **已知限制**　Z690 / UHD 770 曾在发送端采集时发生 GPU 重置，请勿尝试复现。Intel 端存在停测标记时只能接收。SV9 在 macOS 15 下有 HiDPI 闪烁及偶发唤醒黑边记录。遇到卡死、黑屏或重置，请停止测试。
- **反馈**　写明系统构建、芯片和接口、操作、结果和未测项。成功、失败、部分可用都欢迎。优先征集扩展坞、多外屏、不同面板、第 12 / 14 代 Intel 和跨日使用记录。只发脱敏摘要，勿上传原始报告、个人信息、设备码或完整 EFI。
- **使用边界**　现有功能全部免费，无需激活。补足测试空缺也可计为[贡献](https://github.com/Audrey-cn/MacField/blob/main/CONTRIBUTING.md)。

## Install from GitHub

1. Download one ZIP and `SHA256SUMS` from the [Beta 1 release](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1). Check About This Mac. Choose `arm64` for Apple silicon or `x86_64` for Intel.
2. In the downloads folder, run `shasum -a 256 XeControl-2.52.1-build139-Beta1-arm64.zip` using the actual filename. Compare the result with the matching line in `SHA256SUMS`. A checksum checks file integrity, not publisher identity.
3. If you trust the source and the checksum matches, unzip the app, keep it separate from existing copies and try opening it. This build is ad hoc signed, without Developer ID signing or Apple notarization.
4. If macOS cannot verify the developer, proceed only if you understand the risk and trust the source. In System Settings → Privacy & Security, choose Open Anyway for XeControl and confirm. Keep system protections enabled. Stop if the checksum differs or macOS reports damage or malware. [Apple guidance](https://support.apple.com/en-us/102445)

## Try one task you already do

Build from current main to use the graphics readback check in Overview → Run checkup. Expand the results to see the Metal entry. It uses a built-in scene to verify a filter, three split positions, the earlier image and buffer release. Background refreshes do not render the scene. The existing Beta 1 download is unchanged.

Check the hardware detected in Overview. For an external display, compare its model, desktop size, HiDPI and refresh rate. If you already use Device Hub, note the sender, both chips and whether picture and sound worked. One observation helps. No EFI changes, restarts or additional permissions are needed for a hardware report.

- **Version**　Targets macOS 14 or later. Beta has separate preferences and preview recovery records. Keep it apart from existing copies and run only one at a time.
- **Distribution**　Built from [public source](https://github.com/Audrey-cn/MacField/tree/main/tools/XeControl). The package omits the private updater, experimental media helpers, CCS library and EFI.
- **Known issues**　A Z690 / UHD 770 sender experienced GPU resets. Please do not reproduce this. An Intel Mac with an active testing hold can only receive. SV9 on macOS 15 has shown HiDPI flicker and occasional borders after wake. Stop at a hang, blank display or reset.
- **Reports**　Include the OS build, chip, connection, action, outcome and anything untested. Successes and partial results matter too. Docks, multiple monitors, new panels, 12th / 14th generation Intel systems and overnight use are especially useful. Remove identifiers and private data. Keep raw reports and complete EFI folders private.
- **Access**　All existing features remain free with no activation. Tests that fill a coverage gap can [qualify as contributions](https://github.com/Audrey-cn/MacField/blob/main/CONTRIBUTING.md).
