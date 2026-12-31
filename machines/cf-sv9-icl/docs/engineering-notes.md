# CF-SV9 工程排错笔记

Sonoma 14.7.7 和 Sequoia 15.6 的历史记录。固件偏移来自 V2.00L27 的 IFR 分析。不同版本先核对变量布局和原值，保留回退手段。以下记录仅供复查。

## 1. 核显、内屏背光与 Type-C 一线通外接屏

### 1.1 致命避坑：`enable-dpcd-max-link-rate-fix`
- **现象**：在早期迭代（`v1.2` / `v1.4`）中尝试加入 `enable-dpcd-max-link-rate-fix`，在 CF-SV9 的 `1920×1200 (16:10)` eDP 内屏上会**触发启动内核崩溃（Kernel Panic）**，无法进入桌面。
- **结论**：**严禁**在本机 `DeviceProperties -> PciRoot(0x0)/Pci(0x2,0x0)` 中添加 `enable-dpcd-max-link-rate-fix`。内屏亮度仅需 `SSDT-PNLF`（`_UID = 0x13`）+ `enable-backlight-registers-fix = 01000000` 即可原生平滑调节。

### 1.2 攻克 Type-C DP Alt Mode 外接便携屏
- **现象**：核显使用 `AAPL,ig-platform-id = 0900A53E` + `device-id = A53E0000` 后内屏正常，但插入 Type-C 一线通便携屏**仅能供电，完全无画面信号**。
- **推论**：CF-SV9 的 Type-C 口经由 Intel JHL7540 Titan Ridge 雷电控制器输出 DP 信号；macOS 的 Apple AGDC（Apple Graphics Device Control）会对非白果雷电/DP 链路执行握手校验，导致输出被静默拦截。
- **最终解**：在 `boot-args` 中加入 **`igfxonln=1 igfxagdc=0`**（配合 `0900A53E` 原生 CFL DP busid），重启后 Type-C 一线通便携屏瞬间点亮，支持热插拔与扩展/镜像显示。

### 1.3 HDMI 底层芯片透视（MegaChips `MCDP2900`）与 BIOS 64 MB DVMT 解锁
- **硬件拓扑（Linux `i915_display_info` + PCI `00:02.0 @ 0x50`）**：
  1. 松下 CF-SV9 的 HDMI 2.0 口背后是挂在 `DDI C / DP-2`（`con2`）上的 **MegaChips `MCDP2900`（DP 1.4 → HDMI 2.0 主动协议转换芯片）**，核显必须发送原生 **`00040000`（DP）** 信号（强行改为 `00080000` 会黑屏/花屏）。
  2. 松下原厂 BIOS（`V2.00L16`）默认将 **DVMT Pre-Allocated 锁死在 32 MB**（PCI `00:02.0 @ 0x50` `GMS = 0x01`），未解锁前必须在 `config.plist` 中保留 `framebuffer-stolenmem = 19 MB / fbmem = 9 MB` 才能启动。
- **BIOS 64 MB DVMT 精确解锁偏移（实测通过，不刷写 BIOS 芯片）**：
  - `SaSetup` 长度为 `0x21B`。    - `0xF5` = `DVMT Pre-Allocated`（默认 `0x01` = 32M，改为 **`0x02` = 64M**）
    - `0xF6` = `DVMT Total Gfx Mem`（默认 `0x03` = MAX，可用于写前双字节校验）
  - 使用 `setup_var.efi (v0.3.1)` 在 `OpenShell` 中校验并写入 `SaSetup:0xF5=0x02` 后，可移除 `stolenmem/fbmem` 限速补丁，内核 `Display Pipe Underrun` 直接从 15 次降为 **0 次**。
- **HDMI 使用要点**：
  - 冷启动时若已插着 HDMI 线，`MCDP2900` 会停留在 BIOS GOP 异常状态；**合盖休眠 3 秒唤醒后再插 HDMI**（或进桌面后再热插）即可让 `MCDP2900` 复位并瞬间清晰输出，所有分辨率稳定无 `Underrun`。日常更推荐直接使用 **Type-C 一线通**。

---

## 2. 松下标志性圆形触摸板（Synaptics TM3562-003）

### 2.1 为什么 `VoodooI2CHID` 完全没反应？
- **取证**：在 Linux 与 `ioreg` 中检查设备 `06CB:CDEA`（`Synaptics TM3562-003`），发现其 HID 描述符的 `UsagePage` 是 **`0xFF00`（Synaptics 私有 RMI4-over-I2C-HID）**，而**不是**微软 Precision Touchpad 的 `0x0D`。
- **方案**：移除 `VoodooI2CHID.kext`，改用 **`VoodooI2C 2.9.1 + VoodooRMI 1.4.3`（`RMII2C.kext` + `VoodooInput 1.1.7`）**，配合 `SSDT-GPI0` 启用原生 GPIO 中断。

### 2.2 避坑：严禁 `-vi2c-force-polling`
- **现象**：曾尝试添加 `-vi2c-force-polling` 排查触控间歇失灵，反而导致启动异常。
- **实测结论**：本机 `VoodooGPIO` + `SSDT-GPI0` 的原生中断完全正常，**绝对不要加 `-vi2c-force-polling`**。

### 2.3 圆盘边框导致的单指光标疯狂抖动与防误触平衡
- **现象**：为扩大圆形小触控板的有效操作区，曾将 `VoodooRMI` 的 `PalmRejectionHeight` 设为 `0`、`PalmRejectionWidth` 设为 `25`。结果单指轻触时鼠标光标**左右疯狂跳动**。
- **根因**：松下圆形触摸板边缘下凹且紧贴掌托边框，关闭高度防误触后，手指边缘与边框产生的寄生电容会被持续识别为多点触控。
- **最终平衡参数**（写入 `VoodooRMI.kext/Contents/Info.plist`）：
  ```text
  PalmRejectionWidth     = 12
  PalmRejectionHeight    = 35
  MinYDiffThumbDetection = 300
  ```
  实测单指精准不抖、双指顺滑滚动，彻底收口。

---

## 3. 内置阵列麦克风（Intel SST DMIC）—— 最大突破

### 3.1 背景
CF-SV9 的板载扬声器接在 Realtek ALC295 模拟编解码器上（`AppleALC 1.9.8` + `alcid=28` 即可发声），但**内置双麦阵列直接挂在 Intel cAVS 1.8 SST DSP（`8086:02c8`）的 PDM/DMIC 总线上**。因此单靠 `AppleALC` 时，系统设置里虽然看得到「内建麦克风」，但电平条永远是一条直线。

### 3.2 深度排查过程（从 `v1.0.4` 失败到锁定源码根因）
1. **第一轮测试（`IntelSSTDMIC v1.0.4` 官方发布版 + `-sstdmiclayout=5`）**：
   - 查 `ioreg -r -n IntelSSTDMIC -l`：驱动已成功识别 Comet Lake 平台（`PlatformFamily=CometLake`, `EngineClass=CmlDspAudioEngine`, `Ready=Yes`, `DspActive=Yes`），但 `DspAlive=No`, `HookCalls=0`, `HookStreamOurs=0`。
2. **第二轮测试（追加 `-sstdmicforce`）**：
   - 重启后录音依然无波动。
   - Lilu 钩子已触发，仍未进入 `startSession()`。
3. 对照 `AppleHDAEngineInput` 的描述和输入选择，确认引擎名为 `DevShortNameIn`，输入源为 `InternalMic`。
   - 检查 `v1.0.4` 二进制字符串（`strings IntelSSTDMIC`）：**`v1.0.4` 仅硬编码匹配 `"DevShortNameIMic"`**，遇到 `"DevShortNameIn"` 时 `noteEngine()` 直接返回 `false` 跳过！
   - 进一步检视上游 `qqaoshi888/IntelSSTDMIC` 的 `main` 分支（commit `552b9a8`，合并了 PR #5/#6/#7/#9，当时尚未发新 Release），发现上游刚刚合入：
     - `isInternalMicEngine()` 对 `"DevShortNameIn"` + `offersInternalMicSource("InternalMic")` 的精确匹配；
     - 系统输入音量滑块联动 + 软限幅防爆音（soft-knee limiter）；
     - 休眠唤醒后的 DSP 状态重武装（PR #6）与 `ioreg` 诊断刷新。

### 3.3 本地编译与实测验证
- 使用 Apple Command Line Tools（`clang++`）+ `MacKernelSDK` + `Lilu 1.7.2 DEBUG SDK` 本地编译 `main @ 552b9a8`（内嵌 6 套布局含 Comet Lake Layout 5 & 6）。
- 语音备忘录与声音输入面板均收到声音。布局 5 的 DSP 就绪，输入滑块可调。
- **合盖 S3 睡眠 → 唤醒复测**：唤醒后麦克风依然正常收音，无掉线、无爆音。

---

## 4. F 排快捷键（亮度 / 调度中心 / 音量）

- **踩坑 1**：最初在 Karabiner 中映射到 `consumer_key_code: display_brightness_decrement/increment` 与 `key_code: f14/f15`，在 macOS 14.7.7 + PS2 键盘上均未触发系统亮度条。
- **踩坑 2**：排查 `sudo sfltool dumpbtm` 发现 `Karabiner-Elements Privileged Daemons`（`karabiner_grabber`）处于 `disallowed` 状态，导致所有自定义键位均未拦截（用户按 `Fn+F4/F5/F6` 生效其实走的是松下主板硬件媒体键）。
- **最终解**：
  1. [日文键盘配置](../extras/karabiner.json) 通过 `apple_vendor_keyboard_key_code` 映射 F1–F3，Fn+F4–F6 使用硬件媒体键。
  2. 在登录项启用 Karabiner 后台服务，并授予 `karabiner_grabber` 输入监控权限。

---

## 5. O2 Micro OZ777 SD 读卡器（`1217:8520`）

- 在 `DeviceProperties` 中对 `PciRoot(0x0)/Pci(0x1D,0x0)/Pci(0x0,0x0)` 注入：
  - `compatible = "pci14e4,16bc"`（仿冒 Broadcom 原生 SDXC 控制器）
- 重启后在 `ioreg` 中已确认 macOS 原生 **`AppleSDXC (3.5.2)`** 与 **`AppleSDXCSlot@1`** 成功加载激活（因手头暂无物理 SD 卡，实卡读写待后续补测，欢迎社区反馈）。

---

## 6. 供电与睡眠

历史电源设置见[恢复脚本](../extras/post-install.sh)。电池管理使用 ECEnabler 1.0.6，搭配 SSDT-PLUG、SSDT-EC-USBX 和 SSDT-PMC。

## 7. S3 睡眠

出厂 S0ix 配置下，DSDT 缺少 `_S3`，系统因 `kPMPCIUnsupported` 无法进入睡眠。合盖仅熄屏时风扇持续运转，6 小时掉电约 20%。

1. V2.00L27 的 IFR 显示 `Setup` 变量库 ID 为 1，长度为 `0xC8E`。历史测试将偏移 `0x14` 的 Low Power S0 Idle Capability 设为 0。
2. **注入 `SSDT-S3.aml` 补齐 `_S3` 睡眠对象**：
   定义 `Name (_S3, Package (0x04) { 0x05, 0x05, Zero, Zero })`，重启后 `kPMPCIUnsupported` 立刻消失，`IOSleepSupported = Yes`。
3. **定位 `XDCI` 0.8 ms 秒醒并注入 `SSDT-GPRW.aml`**：
   单独补齐睡眠对象后，USB 控制器在约 0.8 毫秒内唤醒系统。
   反编译 CF-SV9 原厂 `DSDT`，发现全表存在 32 处 `GPRW` 调用（`XDCI` / `XHC` 的 `_PRW` 均调用 `GPRW (0x6D, 0x04)`），且 `Method (GPRW, 2, NotSerialized)` 字节码 `4750525702` 全表唯一。添加 OpenCore `ACPI -> Patch`（`4750525702 → 5850525702`，即 `GPRW → XPRW`）并配对 `SSDT-GPRW.aml`（拦截 `0x6D` / `0x0D` 返回 `Zero`）。

### 7.3 Sequoia 15.6 实测

移除 HibernationFixup 后，合盖约 30 秒进入 S3，电源灯缓慢闪烁，风扇停转。开盖由 LID0 唤醒，耗时约 2.47 秒。Wi-Fi、触控板和内置麦克风恢复正常。累计 25 次睡醒未出现崩溃或 XDCI 误唤醒，14 小时纯电池合盖掉电约 4.1%。

### 7.4 AirDrop

AX201 未提供原生 AWDL 接口。Sequoia 15.6 在同网同账号条件下完成了文件和照片传输，具体传输路径仍待确认。

### 7.5 OpenCore 启动选择器

将 `Misc → Security → ScanPolicy` 从 0 调整为 `0x290303` 后，选择器不再显示多余的 EFI 分区占位项。
