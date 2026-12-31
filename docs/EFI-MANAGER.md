# EFI 驱动与版本差异

取更新前和候选两份私有副本。用 `uname -r` 记录目标 Darwin 版本。异机检查以目标机版本为准。XeControl 的「维护 → EFI 管理 → 目录与差异」可选择候选目录，再添加旧配置，按旧版到候选的方向读差异。

1. 检查完整 EFI 中的 BOOT、OC、ACPI、UEFI 驱动和内核扩展。只选配置文件时，关联文件和启动入口仍待核实。
2. 按 Enabled、架构及 MinKernel、MaxKernel 筛选 Kernel/Add。核对 BundlePath、Info.plist 和可执行文件。Lilu 在依赖插件之前，WhateverXe 与 WhateverGreen 互斥。
3. 用 `kmutil showloaded` 核对本机实际加载项。若磁盘文件和运行结果不符，先查本次启动的 ESP，再检查内核范围和依赖。配置相同也要逐文件比较。

例如 Kernel/Add #4 指原数组第四项，禁用项也计数。若它只适用于 Darwin 24，macOS 26 的 Darwin 25 上缺席符合过滤规则。恢复旧副本后重新检查。离线通过仍需独立引导验证。参见 [EFI 回退](EFI-ROLLBACK.md)。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom drivers` 查看排查入口。参阅 [案例](CASES.md)。
