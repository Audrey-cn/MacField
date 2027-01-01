# 媒体组件与固件只读核对

先停止相关负载，保留已有保护。若已安装 XeControl，运行 `xecontrol media --json`。检查 `protection.hold`、`protection.resets24h` 和 `testingPaused`。账户或全机停测标记、近期 GPU 重启、读取失败都可能触发暂停。缺少计数按未知处理。XeControl 一键体检按文件创建时间显示本次开机以来的新报告数。旧报告被更新仍计入 24 小时保护，重启不会清除保护。无法读取开机时间时省略本次开机统计。按故障时间比对已有报告，区分本次新增和历史记录。

1. 对照已加载驱动与固件状态。分别记录系统 VA 包、应用 Helpers 和用户工具目录的库版本。检查 `appSource` 确认实际检查了哪份应用。
2. 对可信本地文件用 `otool -L "$wrapper"` 查看声明依赖，用 `nm -gU "$library"` 核对导出。遇到 `@loader_path` 时从加载方所在目录解析。缺文件或符号信息不足时保留未知。
3. `sameExports` 表示接口名相同而文件不同。即使 `linkedOnDisk` 成立，运行时选路、解码质量和稳定性仍需各自的历史证据。

Z690 样本中系统库少了 HEVC 专用导出，VP9 包装层所需的统一接口仍在。仅凭差异无法定位 VP9 故障。保留各自原件，撤销临时工具路径改动。禁止互换库、解除保护或启动编解码实验。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom media` 查看排查入口。参阅 [案例](CASES.md)。
