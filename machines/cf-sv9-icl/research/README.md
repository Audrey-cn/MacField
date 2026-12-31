# CF-SV9 研究资料

[工程笔记](../docs/engineering-notes.md) 汇总了固件变量、显示链路、触控板、音频和睡眠的排查方法。[恢复指南](../docs/recovery.md) 说明如何回到已知可用的配置。

- [IntelSSTDMIC](src/IntelSSTDMIC/) 提供内置数字麦克风驱动。排查输入匹配时，先核对引擎描述和输入源，再检查 DSP 是否在录音期间启动。
- [Lilu](src/Lilu/) 和 [MacKernelSDK](src/MacKernelSDK/) 用于驱动开发。历史编译使用 Lilu 1.7.2 DEBUG SDK。
- [itlwm](src/itlwm/) 用于无线驱动研究。历史 Sequoia 加载的 AirportItlwm 2.4.0 与上游 alpha 7204c69 的 RELEASE 构建不同，版本号相同也需核对构建来源。

这些源码供研究参考。项目第一阶段面向 Tahoe，旧系统经验仅供对照。
