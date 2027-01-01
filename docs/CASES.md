# MacField 兼容案例

第一阶段聚焦 macOS 26 Tahoe。第 12 代和第 14 代 Intel 处理器尚无对应案例。下表按系统构建号、CPU 和显卡组合列出实测范围，设备编号采用 PCI 厂商 ID 和设备 ID。

## macOS 26（25G342）

| 机型与配置 | 启动与显示 | 电源、唤醒与媒体 |
| --- | --- | --- |
| SV1 · 第 11 代 i5-1135G7 · 核显 `8086:9a49`（历史记录） | Type-C 和 HDMI 自动启动分别约 16 秒和 25.2 秒。两口均达到 1920 × 1200、59 Hz，Metal 2。 | 变频正常，熄屏后可恢复。强制 S3 唤醒失败，单接 HDMI 关机有嵌入式控制器锁死风险。缺少编解码实测。 |
| Z690 · 第 13 代 i9-13900 · UHD 770 `8086:a780` + RX 5700 XT `1002:731f`（当前配置） | 进入桌面，主屏接核显。两卡均报告 Metal 3。修正核显扫描缓冲布局后，双向改接画面清晰。 | 保留 180 W 设置，长期稳定性待验证。已有睡醒和定时唤醒记录，连续 30 轮待验。媒体硬件测试暂停。 |
| Z690 · 第 13 代 i9-13900 · UHD 770 `8086:a780` + RX 6500 XT `1002:743f`（历史配置） | 预接主板 HDMI 后重启进入桌面。系统识别两卡，从独显改接核显时曾出现一次条带错位，原因未定。 | 功耗与电源管理缺少记录，睡醒未测。媒体硬件测试暂停。 |

<a id="blender"></a>

### UHD 770 能否渲染出一张图？

在 Blender 4.2.5 EEVEE Next 的测试场景中，桌面已经可以正常显示，材质编译却使后续管线连续失败。跟踪首个失败点发现，应用选择了驱动编译器无法处理的纹理数组原子操作。专用适配改用 Blender 自带的缓冲区实现后，59 条计算管线和 11 条渲染管线都通过编译，输出 PNG。另一次连续渲染完成 12 帧。

继续检查两次出图的阴影计算，发现并修复 192 次线程组缩小的问题。[对照原图和调度记录](../tools/Metal3Bridge/README.md#blender)可离线核验。另有 [M1 Max 原生着色器对照](../tools/Metal3Bridge/README.md#native)和 [Qwen 推理复测](../tools/Metal3Bridge/README.md#inference)。

这组数据只覆盖上述应用版本、测试场景和专用适配。XeControl Beta 不带这项适配。其他场景、长期渲染和其他机型还需独立验证。

<a id="truck-town"></a>

### Z690 双显卡 · Truck Town 的背光面为何偏黑？

在 i9-13900、UHD 770 与 RX 5700 XT 上，用 Godot 4.3、MoltenVK 1.2.9 运行同一份 [Truck Town](https://github.com/godotengine/godot-demo-projects/tree/52e30044658448149b04e8f69b475eebbfbd8f6e/3d/truck_town)。两卡都能驾驶、换视角、返回菜单和重开。Forward+ 默认设置下，核显渲染的房屋背面明显偏黑。14 次正式运行没有新增 GPU 重置报告。

| 960 × 540 · 两次运行合计 360 帧 | UHD 770 平均每帧 | RX 5700 XT 平均每帧 | 两卡 RGB 平均绝对差（0–255） |
| --- | ---: | ---: | ---: |
| Mobile 默认 | 15.27 ms | 2.61 ms | 0.43 |
| Forward+ 默认 | 17.72 ms | 2.57 ms | 7.36 |
| Forward+ 关闭天空反射纹理数组 | 17.56 ms | 3.00 ms | 0.40 |

**只在测试项目副本里验证。** 在 `[rendering]` 下将 [`reflections/sky_reflections/texture_array_reflections`](https://docs.godotengine.org/en/4.3/classes/class_projectsettings.html#class-projectsettings-property-rendering-reflections-sky-reflections-texture-array-reflections) 设为 `false` 后重开，背光面恢复。撤掉覆盖再开，差异回到 7.36。此设置会改变反射质量，两卡都受影响。Mobile 保留数组也能正常出图。问题收窄到这台机器的 Forward+ 天空反射数组路径，尚未分清是[生成](https://github.com/godotengine/godot/blob/4.3-stable/servers/rendering/renderer_rd/environment/sky.cpp#L439-L505)还是[采样](https://github.com/godotengine/godot/blob/4.3-stable/servers/rendering/renderer_rd/shaders/forward_clustered/scene_forward_clustered.glsl#L1352-L1365)出错。

[逐轮数据](../tools/Metal3Bridge/evidence/truck-town.csv)按实际渲染卡配对，末两行复用之前的独显参照。白天选 MiniVan，关闭垂直同步，固定模拟步长 1/60 秒。预热 60 帧后加速 140 帧、制动 40 帧，每 60 帧换视角。用 `frame_post_draw` 间的墙钟时间计量引擎绘制，实际显示帧率未测。计时结束后按俯视、车外、车内顺序每隔 6 帧读回一张图。每对共 1,555,200 像素，`pixels_over_8` 统计任一 RGB 通道绝对差大于 8 的像素。结果限此 Vulkan 演示，原生 Metal、切到其他应用再切回和商业游戏仍需[独立实测](https://github.com/Audrey-cn/MacField/issues/new?template=game-compatibility.yml)。

<a id="z690-hold"></a>

### Z690 的投屏发送限制

一次调试构建在发送端读取首帧像素时出现异常。采集回调收到一帧，编码器提交零帧。随后内核报告 IntelAccelerator 等待超时，WindowServer 对应的 UHD 770 渲染队列停滞。视频队列当时空闲。退出应用后仍有重置，无法仅凭时间顺序认定是某个编码器或某行代码导致的。

调试读回已移除。XeControl 139 在 Intel 机器检测到明确的停测标记时保留发现和接收，暂停发送。此保护不依据历史报告数量，也不能推断未设置标记的同型号设备一定安全。请勿为提交反馈重现此故障。

## macOS 15 历史对照

| 机型与配置 | 启动与显示 | 电源、唤醒与媒体 |
| --- | --- | --- |
| SV9 · 第 10 代 i5-10310U · 核显 `8086:3ea5` · Sequoia 15.6（24G84） | 启动至桌面，内屏切换后恢复。Metal 3 渲染读回的 16 个像素均正确。 | 已读取电池和供电策略，续航待测。一次睡醒后桌面和 Dock 正常，黑边再现时的自动恢复待验。已有核显硬解记录，摄像与录音回放待测。 |

对照时先核对独显编号。两套 13900 配置的改接结果各自适用。判断唤醒表现时，区分显示器熄屏后重新亮屏和整机睡眠后恢复。SV9 的记录仅覆盖 macOS 15。

<a id="continuity"></a>

## 同一张桌上，两种跨机操作

在 13900 的两块实体屏旁放一台 M1 Max。通过苹果的[通用控制](https://support.apple.com/zh-cn/102459)，指针可跨到 M1 操作它自己的应用。实测系统一度移除 M1，约四分半钟后重新发现，下一秒双端恢复连接。此时 SV9 仍在通过 XeControl 向 M1 扩展桌面。两套功能各自建立连接，通用控制仍受系统的账户和设备要求约束。

<a id="lan"></a>

## 局域网投屏，两种时间不能混用

两端运行 XeControl，[局域网发现和逐次邀请](../tools/XeControl/LanDisplay.swift)不校验 Apple 账户。不同账户的独立实机验证仍待补充。只在可信网络使用。选区内出现的通知也会传送，单窗口和选区共享时声音留在本机。允许共享系统声音时，所有应用的输出都可能传送，麦克风不在其中。

| 版本与场景 | 采样内容 | 中位数 / 第 95 百分位 |
| --- | --- | ---: |
| 108 · SV9 → M1 Max，扩展桌面 623 秒 | 采集到接收端播放器入队。提交和收到各 16,455 帧，入队 16,015 帧。 | 56.42 / 185.54 ms |
| 133 · SV9 → M1 Max，双端播放 | 声音播放回调与画面标记的绝对时间差，30 次配对。 | 10.78 / 18.06 ms |
| 133 · M1 Max → SV9，双端播放 | 同一方法反向测量，30 次配对。 | 13.46 / 27.96 ms |

入队之后仍需显示。两种计时都不包含面板发光、扬声器实际出声等物理响应。构建 133 在 SV9 → M1 Max 方向另用独立窗口采样，30 次配对，结果为 4.92 / 36.84 ms。也遇到过画面标记缺失和音频过期。以上为不同阶段的历史测量，无法据此推断所有网络下的延迟或与 AirPlay 的速度差。

[视频节奏控制](../tools/XeControl/LanVideoPacing.swift)按持续积压程度降低待编码帧的进入频率，并在队列恢复后逐档提升。60、30、20 是上限。另见[音画时钟](../tools/XeControl/LanMediaClock.swift)与[窗口和全屏空间](../tools/XeControl/LanViewerModes.swift)。

## 社区待复现 · CF-FV1 内屏

旧 SV1 项目的第一条反馈来自 CF-FV1（i5-1145G7、Monterey）。使用 SV1 HDMI 配置后，外接 Dell 屏幕能出画并开启 HiDPI，内屏仍黑。此例未解决，不能据此外推 FV1 的兼容性。

先核对配置是否保留无内屏主板专用的 `-sv1-no-edp`。再分别观察固件阶段和进入桌面后的背光、斜照是否可见微弱图像，以及外屏是否仍有信号。系统列出 LCD 只能说明已枚举，不能证明 eDP 链路和背光已正常。欢迎补充面板型号与脱敏结果。
