# 显示模式、闪烁与色彩

记录每块屏的逻辑尺寸、渲染像素、面板原生尺寸和刷新率。标明是否镜像、是否接扩展坞。用 `system_profiler SPDisplaysDataType` 核对系统报告，缺少的尺寸保留未知。

1. 闪烁时记录窗口动作和发生时间。若已有屏幕录制与外部照片，对照异常是否进入录制。只在现场可见时继续查输出链路。
2. 在系统设置或已安装的 XeControl 中只预览一块屏的已知可用模式。对照另一屏的尺寸和色彩。异常时撤销或等预览超时，断线重连后重新读回原档位。
3. 暗屏先核对供电和显示器菜单。分别记录 DDC 背光、对比度、ICC 配置及软件 RGB 曲线。硬件可能把目标值取整。恢复原值后再检查，避免多个调光工具同时写入。

## 逐屏反馈 / Display reports

各品牌均可参与。内屏、直连或接坞都可以，单屏填一行即可。多屏按位置逐屏填写，有同屏旧记录可加一行对照。只填已知信息，缺项写未知，省略设备标识。无需拔插或改设置。

All brands are welcome. One row is enough for a single screen, whether built-in, directly connected or docked. For multiple screens, use one row per position. Add an earlier observation of the same screen if available. Mark gaps unknown, omit device IDs and leave cables and settings as they are.

- 中文 `机型 · macOS 版本 · 显卡 | 屏幕位置 | 视频路径 | 供电 | 单屏／独立／镜像 | 系统识别 | HiDPI | 亮度 | 实际画面`
- English `Model · macOS version · GPU | Screen position | Video path | Power | Single / extended / mirrored | Detected | HiDPI | Brightness | Visible result`

黑屏、闪烁、外设失联或 GPU 重置时立即停测，停止相关负载，保留原接线和设置。
Stop testing and end the related workload immediately if the screen goes blank, flickers, a peripheral disconnects or the GPU resets. Keep the original wiring and settings.

<a id="dual"></a>

## 两块屏都开 2×，轮流切换

Z690 · macOS 26（25G342）· XeControl 2.45.4（96）。为两个型号分别配置缩放模式，保留 EDID。副屏仅拔插时从 56 个模式增加到 72 个，仍没有 2×。正常重启后主屏有 98 个模式，副屏有 114 个，两边才都出现 2×。只看条目数会误判。

| 接口 | 保留的桌面尺寸 | 实际渲染像素 | 切换其中一块时 |
| --- | --- | --- | --- |
| 主板 HDMI · UHD 770 | 2560×1440 · 60 Hz | 5120×2880 | 主屏改为 1920×1080 2× 再恢复，副屏保持 1920×1200 2×。 |
| 独显 HDMI · RX 5700 XT | 1920×1200 · 59.875 Hz | 3840×2400 | 副屏改为 1600×1000 2× 再恢复，主屏保持 2560×1440 2×。 |

两块实体屏直接使用系统模式，没有创建虚拟屏或启用本机串流。测试进程退出后再次读取，两档均保留。2× 改变渲染像素，面板物理分辨率不变。首次补充模式可能需要管理员确认和重启，其他面板需单独验证。

<a id="dim"></a>

## 同一块便携屏的两次暗屏

| 场景 | 只改一个变量 | 结果 |
| --- | --- | --- |
| 13900 · HDMI 视频，USB-C 供电 | 背光读数为 100/100，保持不动。只把副屏对比度从 0 调到 50。 | 现场确认白底和文字明显变亮。后来分别写入 5、50、100 三档背光，硬件回读一致。50 只适用于此次对照。 |
| M1 Max · USB-C 直连 | 退出其他调光工具，复现三色通道一致的线性暗曲线。外屏背光为 95，启动构建 126。 | 约 6 秒内白色输出从 9.77% 回到 100%，内屏保持 100%。恢复操作可撤销，测试后复原。 |

白色输出百分比取自软件曲线，实际亮度还取决于背光与面板。[自动识别代码](../tools/XeControl/DisplayWhitePoint.swift)匹配已知异常曲线并检查其他调光软件。它会保留无法确认用途的曲线。

macOS 15 历史样本中，1920×1200 内屏在逻辑 1600×1000 的 2× 模式下提交 3200×2000，菜单闪烁。保留逻辑尺寸并改用 1× 后现场恢复。短时正常无法排除间歇问题，也不能据此推断 macOS 26 的原因。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom scale` 查看排查入口。参阅 [案例](CASES.md)。
