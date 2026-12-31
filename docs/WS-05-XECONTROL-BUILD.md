# XeControl 增量构建核对

在独立源码副本中记录提交和本地改动。用 `xcode-select -p`、`xcrun --find clang++`、`xcrun --sdk macosx --show-sdk-version` 和 `uname -m` 确认工具链及宿主。用 `file "$binary"` 核对产物架构。Intel 目标应包含 x86_64。

若当前检出包含 `scripts/ws05_clt.py` 和 XeControl 源码，可在仓库根目录运行 `python3 -B scripts/ws05_clt.py`。该检查在临时副本中编译 Topology.cpp 和调用方，只需命令行工具。完整应用另需 Xcode 和 Metal 工具链。

1. 记录首次干净构建、无修改重编、单文件改动、还原和再次干净构建的对象文件及输出。
2. 验证改动只重编受影响对象并重新链接，恢复后与本机基线对照。若缓存失效，恢复原文件，在新的空目录重建。
3. 参考案例中无效 PID 的返回值随测试改动从 0 到 507 再回到 0。增量构建曾比首次更慢，耗时本身不能判定依赖正确性。

交叉编译能验证目标架构和链接，Intel 上的实际运行仍需独立确认。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom build` 查看排查入口。参阅 [案例](CASES.md)。
