# 从零建立兼容性基线

MacField 当前面向 Intel 上的 macOS 26 Tahoe。macOS 15 仅作历史对照。下一阶段研究 Intel 主机上的 ARM 版 macOS 27，分开记录宿主、来宾架构和引导进度。

1. 记录主板、BIOS、CPU、显卡及无线和存储控制器的 PCI ID、显示接线和启动盘。用 `sw_vers`、`uname -m` 和 `uname -r` 标明系统构建与架构。无法启动时从最后可见阶段开始。
2. 在仓库根目录运行 `python3 -B scripts/macfield.py --matrix`，用已有诊断报告定位缺口。完整示例见 [排障手册](TROUBLESHOOTING-PLAYBOOK.md)。
3. 如检出包含 XeControl 源码及开发构建入口，在完整 Xcode 环境运行 `bash tools/XeControl/build.sh --dev`。按构建输出核对本次生成的 CLI 和架构。缺少组件时先完成 MacField 只读核对。
4. 分开记录冷启动、实际出画、输入、音频、网络、磁盘读回和已有睡醒结果。每次仅改一项。异常时恢复原设置，涉及引导时按 [EFI 回退](EFI-ROLLBACK.md) 处理。

例如同一显卡在 macOS 15 可用，升级后只见 PCI 枚举，应重新核对 Darwin 版本和加载驱动。未验证项目留空，保留对照环境。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom baseline` 查看排查入口。参阅 [案例](CASES.md)。
