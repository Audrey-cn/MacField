# Metal 3 on Intel UHD 770

[中文首页](../../README.md#metal3) · [English home](../../README.en.md#metal3) · [Shader](#native) · [Blender](#blender) · [Apps](#apps) · [Textures](#textures) · [llama.cpp](#inference)

**Z690 · Core i9-13900 · UHD 770 (`8086:A780`, rev. 04) · macOS 26 (25G342)**

这里记录的是核显实测。双卡都显示 Metal 3 是另一项[设备识别检查](../../machines/z690-13900-rpl/)。公开源码包括 [PCI 识别](CompilerBridge/xe_pci.hpp)、[图像算子](ImageOps/)、[渲染](Render/)和 [Studio](Studio/)。部分测试使用了额外的实验驱动或应用适配。这里没有通用驱动安装包，XeControl Beta 也不安装这些组件。

The tests below target the Intel GPU. [Dual-GPU enumeration](../../machines/z690-13900-rpl/README.en.md) was a separate check. This directory contains device identification and Studio source. Some experiments required additional driver or application changes outside the public tree and XeControl Beta.

## 应用接入 / Application code

| 模块 / Source | 25G342 · UHD 770 |
| --- | --- |
| [4K 批量导出 / Batch export](Readback/) | Blender 六帧调色与 PNG 导出 2.27 → 1.50 秒。Six frames, excluding Blender rendering. |
| [小块读回 / Readback](Readback/) | 8 KiB 直读 324.605 → 260.394 µs。应用显式调用，四槽复用。 Explicit calls with four idle slots. |
| [资源检查 / Metal checks](Checks/) | 257 张纹理无 ID 冲突，同地址 2 次包装、12 次读取正确。直接与间接绘制各 256 像素匹配。 Stable texture IDs, 12 shared reads and two pixel checks passed. |
| [绘制范围 / Draw range](DrawRange/) | 14 组计算通过，包含空范围和溢出。只生成参数，不提交原生 ICB。 All 14 compute cases passed. No native ICB submission. |
| [立方体纹理写入 / Cube view writes](CubeWrite/) | 预编译与运行时着色器共用修复，保留 8 层反射。 Tested with offline libraries and runtime MSL. |
| [XePlay Direct](../XePlay/) | Wine 11.23 与 DXMT 0.81 独立副本。 Separate runtime with a D3D11 window and offscreen tests. |
| [相机复位 / Reference scenes](Scenes/) | Blender 和 Godot 的 Apple Silicon 对照。 Apple silicon reference only. |

[故障记录分析 / Reading existing GPU reports](../../docs/TROUBLESHOOTING-PLAYBOOK.md#gpu-reports) · [按设备确认限制 / Hardware limits](../../docs/CASES.md#z690-hold)

### Studio 整图读回 / Full-frame readback

[Studio](Studio/Frame.mm) 在 UHD 770 8086:A780 rev 04 上对至少 1920 × 1080 个像素的图像直接拷贝左右矩形。两块共用一次提交，每张图单独持有自己的缓冲。3840 × 2160 下新旧旧新四组各生成 264 张，全部像素一致。剔除整图端点后每侧 524 次，生成中位数从 19.695 降至 7.936 毫秒。SwiftUI 拖动只移动遮罩。实际窗口各拖动 30 次，截图和导出相同。该计时不含上屏和 PNG 编码。

On this UHD 770 the two halves of a large comparison image are copied into a single buffer owned by the published image. At 4K, 524 interior splits per version took a median of 19.695 ms before and 7.936 ms after. Window snapshots and exports matched across 30 automated drags per version. The timing excludes display and PNG encoding. Dragging uses existing previews.

后续实测发现，图片释放后驱动还会复用相同的内存映射。当前主线保留原生预览，分割导出用[应用管理的内存](ImageOps/OutputBuffer.hpp)。每帧最多保留一块闲置缓冲，最后一位读者释放后才能复用。压力提醒、睡眠或关图会使缓存失效。另一次 4K 交叉测试每侧各 524 次，生成中位数从 7.916 降至 6.462 毫秒，反序复测为 7.900 → 6.421 毫秒。独立长测结束后少驻留 31.64 MiB。日用窗口导出时峰值约多一张图，关图后占用接近，未观察到切换滤镜提速。

A later test found that the driver reused mappings after the images were released. Studio now keeps native preview storage and uses app-owned pages for split exports. A frame can hold one idle output after the last reader releases it. Pressure, sleep or closing the image invalidates it. In a separate comparison of 524 interior splits per version, median generation time fell from 7.916 to 6.462 ms. A reverse-order repeat measured 7.900 vs. 6.421 ms. The standalone test retained 31.64 MiB less driver memory. Windowed export peaked about one image higher, with similar footprint after close. Filter switching showed no speedup.

使用源码构建的 [XeControl 一键体检](../XeControl/BETA.md)即可复核内置场景。自动化验收可在同一应用包运行 `XeControl.app/Contents/MacOS/XeControl --studio-verify`。保留已有保护，遇到重置、黑屏或卡死立即停止。

Use Run checkup in a source build of XeControl for the built-in scene. The packaged executable also accepts `--studio-verify`. Keep existing holds in place and stop on a reset, blank screen or freeze.

## 离线核对 · Check the numbers offline

在仓库根目录运行。只需 Python 3.9+，不读取你的 EFI、模型或 GPU。

Run from the repository root with Python 3.9+. The script reads only the published CSV files.

```sh
python3 -B tools/Metal3Bridge/check.py
```

[核对脚本](check.py)直接比较着色器输出，复算吞吐量和调度数量。模型生成结果仅有摘要和首异索引，不能从摘要重建逐个 token。

The script compares shader bytes and recomputes rates and dispatch totals. For token sequences it compares recorded digests. The first differing index comes from the original run.

<a id="native"></a>

## 原生着色器对照 · Native M1 Max vs. Intel

同一份 512 字节输入，128 个线程。M1 Max 在原生 MSL 3.2 和转换后的 MSL 3.0 下全宽运行，输出完全相同。跨机比较时，先保留全宽输出，再单独运行一次 M1 原生对照。

All runs used the same 512-byte input and 128 threads. Native MSL 3.2 and translated MSL 3.0 matched at full width on the M1 Max. We kept the full-width runs and made a separate native M1 control.

| [输出字节 · Captures](evidence/shader.csv) | 实测组宽 · Lanes | 参与求和 · Contributors | Sum | 与 Intel 相同 · Matching bytes |
| --- | ---: | ---: | ---: | ---: |
| M1 Max · native 3.2 | 32 | 32 | 144 | 5,536 / 5,920 |
| M1 Max · translated 3.0 | 32 | 32 | 144 | 5,536 / 5,920 |
| M1 Max · native 3.2 control | 32 | 8 | 36 | **5,920 / 5,920** |
| UHD 770 · translated 3.0 | 8 | 8 | 36 | Reference |

![Byte differences in the two native M1 Max comparisons with Intel](../../docs/media/shader-en.png)

每组依次加 1 至 8，8 路合计 36，32 路合计 144。Intel 管线报告宽度为 16，这个着色器实际读到 8。384 个差异字节全部位于 128 个 `outF.z` 求和结果内。对照组只把 M1 其余 24 路的求和输入置零，保留原有组宽。直接比较全部输出，未屏蔽字段或设置误差容限。

Each set of eight lanes adds 1 through 8. The Intel pipeline reported 16 lanes, but this shader observed eight. All 384 differing bytes fell in the 128 `outF.z` sum results. The native control kept the M1 group width at 32 and contributed zero from the other 24 lanes. We compared every byte without masking or tolerance. The result applies to this kernel and input. It gives no relative speed estimate.

<a id="blender"></a>

## Blender 4.2.5 LTS · EEVEE Next

材质编译时，Intel 编译器无法处理纹理数组原子操作。让这个场景使用 Blender 自带的缓冲区实现后，59 条计算管线和 11 条渲染管线全部通过。另一次连续出图完成 12 帧。

The Intel compiler failed on texture array atomics. Selecting Blender’s buffer fallback let 59 compute and 11 render pipelines compile. A separate run rendered 12 consecutive frames.

**图像已经出来了，阴影计算还有遗漏吗？** 在同一次开机中，使用出厂场景、1920×1080、64 个样本，两次都保留上面的材质修复。两个阴影内核依赖组内同步，必须保留完整线程组。按 [3 组调度记录](evidence/shadows.csv) 复算，192 次缩小的调度全部恢复到 32×32。线程调用由 235,311,104 增到 269,418,496。

Both captures below use the factory scene at 1920×1080, 64 samples, on the same boot with the material fix. The two shadow kernels need group-wide barriers. Requiring intact 32×32 groups corrected 192 truncated dispatches. Multiplying dispatches by groups and threads per group gives **34,107,392 additional thread invocations**.

| [修复前 · Before](evidence/eevee-before.png) | [修复后 · After](evidence/eevee-after.png) |
| --- | --- |
| ![32×28 and 28×16 groups](evidence/eevee-before.png) | ![Full 32×32 groups](evidence/eevee-after.png) |

原图仅 197 个像素的 RGB 有变化，最大通道差 4/255，透明度一致。这里验证了线程覆盖，仍缺独立参照图。

Only 197 pixels changed in RGB, by at most 4/255 per channel. Alpha matched. The trace verifies dispatch coverage. Neither image supplies independent ground truth or a speed benchmark.

<a id="apps"></a>

## 其他运行记录 · Other workloads

| 负载 · Workload | 已验证范围 · Scope |
| --- | --- |
| Godot 4.3 | 修复计算管线创建和 Metal 3.1 动态顶点步长后，在同一 3D PBR 场景核对 GL3、Vulkan Mobile 与 Forward+。GL3 是独立对照。每条路径各自重开两次，输出可复现。<br>After compute pipeline and dynamic vertex stride fixes, GL3, Vulkan Mobile and Forward+ each reproduced their own output on relaunch. GL3 was a separate control. |
| Studio | 24 组图像计算覆盖 38,184 像素，RGB 最大误差 1 个量化单位，透明度无误。分屏渲染 206,885 个像素全部匹配。<br>24 image tests covered 38,184 pixels with at most one RGB quantization step of error and exact alpha. All 206,885 split-render pixels matched. |
| D3D11 · DXMT 0.81 | 自制离屏场景运行两次，每次 8 帧，196,608 个像素逐帧核对通过。真实游戏的切出、恢复和重开仍待验。<br>Two eight-frame offscreen runs matched 196,608 expected pixels. Real-game switching, recovery and relaunch remain open. |

上述三项为实机摘要。该驱动还会在创建空的系统 Metal 二进制归档时返回 `MTLBinaryArchiveDomain` 错误 4。Studio 的专用归档路径只覆盖集成它的应用。

These three rows summarize lab runs. The driver still returned `MTLBinaryArchiveDomain` error 4 for an empty native archive. Studio’s custom archive path requires explicit integration.

<a id="textures"></a>

## 纹理压缩与有效吞吐 · Texture throughput

### 逐纹理选择 · Adaptive allocation

[36 组原始读数 · Measurements](evidence/texture-policy.csv) · [分配策略 · Policy](Render/PrivateCopy.hpp) · [实机程序 · Probe](Render/PrivateCopy.mm) · [离线核对 · Verification](check.py) · [旧对照 · Original data](#textures-before)

最初两次测量里，噪声复制慢了 **4.6%**。同一台 13900 上重新做对照，默认策略下仍慢 **4.0%**。只调整噪声纹理的分配后，6 次同进程比较全部快于默认策略，中位数提高 **4.3%**，回到禁用 CCS 时的水平。渐变保留默认分配。两批基线不同，幅度只在各自批次内比较。

The [original run](#textures-before) showed a **4.6%** drop on noise. A fresh comparison on the same machine reproduced a **4.0%** drop. Changing the allocation for noise beat the default in **all six paired runs**, lifting median throughput **4.3%** and bringing it back to baseline. Gradients kept the default allocation. Compare rates within each batch because the baselines differ.

| 有效 GB/s · Median of six | 禁用 CCS · Off | 默认 · Default | 逐纹理 · Adaptive | 相对禁用 · vs off |
| --- | ---: | ---: | ---: | ---: |
| 渐变 · Gradient | 41.16 | 63.61 | 63.65 | +54.6% |
| 噪声 · Noise | 41.34 | 39.70 | 41.42 | +0.2% |

噪声的 +0.2% 落在测量波动内。每组都在两张 4096×4096 BGRA8 私有纹理之间交替渲染复制 16 趟，着色器不变。36 组均逐字节比对两张纹理，输入摘要与旧记录一致。独立校验另在每个 64×64 块的首像素递增蓝色通道，6 种组合的 4,096 个标记点和其余像素均符合第 15、16 趟预期。这组校验不参与测速。

The +0.2% on noise is within run-to-run variation. Every measurement used the same shader for 16 alternating render copies between two private 4096×4096 BGRA8 textures. Both outputs matched byte for byte across all 36 trials, with the original input digests. A separate untimed check incremented blue at the first pixel of each 64×64 tile. All 4,096 markers and remaining pixels matched generations 15 and 16 across the six combinations.

<details>
<summary>如何选择、复测和退回默认策略 · Selection, reproduction and rollback</summary>

**当前限制 / Current limit**　下列 CCS_E 数据来自旧实验分配器。它写入的进程级开关也由其他渲染线程读取，单独锁住分配操作无法覆盖这些读取。日用系统已移除该写入。请勿据此推算当前系统的压缩收益。

These CCS_E measurements used an earlier allocator. Other rendering threads also read its process-wide flag outside the allocation lock. The current daily driver no longer writes that flag. These rates apply only to the measured allocator.

**适用范围**　实验用的 A780 分配器会把允许创建像素格式视图的目标排除在 CCS 优化之外。普通 Metal 描述符不包含将来写入的像素，所以无法仅凭尺寸和格式判断内容。调用方若已有 CPU 可读的 BGRA8 源，可在创建一对私有目标前交给 `xe_copy::descriptor`。它抽查 256 处邻域，要求横纵两个方向的多通道变化都足够大，同时检查色阶分布。只有符合条件的高噪声图才增加 `MTLTextureUsagePixelFormatView`，图像本身不变。这是针对该实验分配器的选择，Metal 没有承诺所有 GPU 都会这样处理。

**Scope**　This experimental A780 allocator excludes view-capable targets from its CCS override. A descriptor alone cannot tell what pixels a texture will receive. When BGRA8 source bytes are already CPU-accessible, pass them to `xe_copy::descriptor` before creating a private pair. The helper samples 256 neighborhoods for multichannel changes on both axes and checks tonal spread. Only a sufficiently noisy input requests `MTLTextureUsagePixelFormatView`. The pixel format stays the same. Other Metal drivers need separate validation.

```objc
// Include Render/PrivateCopy.hpp in an Objective-C++ caller.
auto desc = xe_copy::descriptor(device, width, height, bgra, length, bytesPerRow);
auto a = [device newTextureWithDescriptor:desc];
auto b = [device newTextureWithDescriptor:desc];
```

无可用样本时调用 `xe_copy::descriptor(device, width, height)` 即可保持默认分配。请勿为分类专门从 GPU 读回。探针复用校验所需的参考像素，计时只含 GPU 复制，不含取样、分配、预热或读回。结果不代表整机、其他应用或 XeControl 已获得同等提速。

Use `xe_copy::descriptor(device, width, height)` to keep the default when no sample is available. Avoid an extra GPU readback for classification. The probe reuses reference pixels needed for validation. GPU times exclude sampling, allocation, warmup and readback. Applications need to adopt this helper. XeControl does not install a system-wide optimization.

**复测条件**　有相同实验驱动的 A780 主机才适合复测。一般读者可直接在仓库根目录运行 `python3 -B tools/Metal3Bridge/check.py` 离线核对。下列命令在本目录构建，额外加 `-DXE_VERIFY_GENERATIONS=1` 可构建独立标记校验版。

**Reproduction**　The live comparison requires the matching experimental A780 driver. Anyone can run `python3 -B tools/Metal3Bridge/check.py` from the repository root offline. Build from this directory, adding `-DXE_VERIFY_GENERATIONS=1` for the separate marker check.

```sh
xcrun clang++ -arch x86_64 -mmacosx-version-min=15.0 -std=c++17 -O2 -fobjc-arc \
  Render/PrivateCopy.mm -framework Metal -framework Foundation -framework IOKit -o private-copy
```

每次仅对独立进程设置 `XE_CCS_DISABLE`。按下表顺序逐次运行，参数 `f` 先默认后自适应，`r` 反序，大写先测噪声。禁用时仅测默认。探针核验 PCI 与分配器。保留媒体停测保护，逐次检查 GPU 重置增量，发生重置、黑屏、超时立即停止。

Set `XE_CCS_DISABLE` only on each child process. Each command takes one argument. `f` runs default first and `r` runs adaptive first. Uppercase puts noise first. With CCS off, only the default route runs. The probe checks PCI identity and allocator. Keep media holds active, check for new GPU resets before and after each process and stop on a reset, blank screen or timeout.

| 顺序 · Process order | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `XE_CCS_DISABLE` | 1 | 0 | 0 | 1 | 1 | 0 | 0 | 1 | 1 | 0 | 0 | 1 |
| 参数 · Argument | f | f | R | F | F | r | F | f | f | F | r | F |

</details>

<a id="textures-before"></a>

### 旧对照 · Original comparison

[初测图表](../../docs/media/metal-zh.png) · [Original chart](../../docs/media/metal-en.png)

[24 组读数 · All 24 samples](evidence/textures.csv) · [XeControl 检测范围 · Component detection](../XeControl/Capabilities.swift#L393-L398)

两张 4096×4096 BGRA8 私有纹理来回复制 16 次。仅在测试进程切换 CCS 策略，依次为禁用、系统默认、系统默认、禁用。每个条件取两次测量的中位数。读回像素与输入一致，同一图案在各次运行中的摘要相同。

The test copied between two 4096×4096 private BGRA8 textures for 16 passes. Process policies ran in off / default / default / off order. Values are medians of two measurements per condition. Both textures read back exactly and each pattern had one digest across runs.

| 描述符 · Descriptor | 渐变 · Gradient (GB/s) | 噪声 · Noise (GB/s) |
| --- | ---: | ---: |
| 默认 · Default | 34.56 → 55.65 | 35.90 → 34.26 |
| 显式无损 · Lossless | 35.43 → 54.93 | 36.24 → 33.30 |
| 关闭 GPU 内容优化 · GPU-optimized contents off | 35.49 → 55.82 | 33.74 → 34.25 |

有效 GB/s = 2 × 4096² × 4 × 16 ÷ GPU 秒数 ÷ 10⁹。它计算逻辑读写量，不能推算实际 DRAM 流量或应用帧率。XeControl 只检测压缩组件。

Effective GB/s counts logical reads and writes using GPU timestamps. Physical memory traffic and application frame rates require separate measurements. XeControl detects component presence only.

<a id="inference"></a>

## 本地模型 · llama.cpp on Intel

[上游问题与早期实验 · Upstream report](https://github.com/ggml-org/llama.cpp/issues/35880) · [单次计时 · Timings](evidence/inference.csv) · [另轮生成摘要 · ID digests](evidence/generation.csv)

**Qwen2.5-0.5B-Instruct Q4_K_M** · 8 CPU threads · context 512 · seed 17 · temperature 0 · 128 requested tokens

| 后端 · Backend | 14 个输入 · Prompt | 127 次解码 · Decode | 输出字节 · Output bytes |
| --- | ---: | ---: | ---: |
| CPU · 0/25 | 103.20 ms · 135.66 token/s | 1,763.75 ms · **72.01 token/s** | 437 |
| UHD 770 Metal · 25/25 | 246.83 ms · 56.72 token/s | 4,208.57 ms · **30.18 token/s** | 427 |

运行脚本记录了模型文件名，计时日志没有权重摘要。这是同一提示、先 CPU 后 Metal 的单次比较。两份输出不同。早期另一次 `llama-bench pp512` 的 **438.67 token/s** 只留有 512 个输入 token 的预填汇总，缺少逐轮值和模型身份，未纳入上表。

The run script names the model. The timing log lacks a weights digest. CPU ran first and Metal second on the same prompt. Text differed. An older **438.67 tokens/s** figure is a prompt-processing summary for a 512-token batch. Model identity and trial timings are missing for that run.

**生成内容为什么有差异？** 另一次固定权重复测中，默认 CPU 与 Metal 在两个提示的第 9、21 个生成 token 首次分歧。对量化矩阵乘保留 FP32 激活、使用 FP64 累加做独立 CPU 参考后，两个提示的 Metal 生成 ID 分别匹配 **24/24、128/128**。长提示实验中只改变激活量化就能翻转两个候选词的排序。该结果仅适用于这两条提示，无法评价通用回答质量。

In a separate fixed-model test, the default CPU and Metal first diverged at generated tokens 9 and 21 (one-based). An independent CPU reference kept FP32 activations and accumulated quantized projections in FP64. It matched Metal on **24/24 and 128/128** generated IDs. Changing activation quantization alone reversed the top two choices in the longer example. These two prompts do not establish general model quality.

[仍待验证 · Open problems](../../README.en.md#open) · [Z690 发送与媒体停测说明 · Paused tests](../../docs/CASES.md#z690-hold)
