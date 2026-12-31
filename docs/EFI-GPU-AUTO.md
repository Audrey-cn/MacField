# 多卡配置与自动选择

固件首屏、OpenCore 注入、macOS 驱动匹配和应用渲染设备应分开检查。先保存当前固件设置及 [EFI 备份](EFI-ROLLBACK.md)。

1. 核对固件主显示选项和插入独显后是否保留核显。若固件已关闭核显，先恢复原设置。记录每个屏幕的物理输入。
2. 用 `ioreg -p IOService -l` 核对每张卡的厂商及设备 ID、显示类别、完整桥链和功能号。设备路径需指向端点，避免误改同卡音频或邻近存储控制器。
3. OpenCore 的 DeviceProperties 按路径注入。Kernel/Add 按启用状态、架构和内核范围筛选，不能按插槽中的 PCI ID 自动切换互斥插件。确保 WhateverXe 与 WhateverGreen 只启用其一。
4. 用 `kmutil showloaded` 和 `system_profiler SPDisplaysDataType` 核对驱动、主屏与 Metal 能力。实际执行设备需由已有应用日志确认。

Z690 的 UHD 770 与 RX 5700 XT 曾同时报告 Metal 3。换成 RX 6500 XT 的另一份记录只见 AMD 帧缓冲，独显加速仍未知。换卡后保留原配置供回退，先核对实际桥链。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom graphics` 查看排查入口。参阅 [案例](CASES.md)。
