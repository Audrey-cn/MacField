# UHD 770 · Cube 写入修复 / Cube view writes

在 Z690、i9-13900、UHD 770（8086:a780 rev 04）、macOS 26 构建 25G342 上，计算着色器写入一个立方体视图时，本应落到第 42–47 面的数据覆盖了第 0–5 面。读取正确数据的原生 Cube 采样测试通过。兼容层保留原始天空反射数组、纹理格式、尺寸和画质设置。它依赖这台机器已有的 Intel 图形驱动和兼容组件。

On the tested system, a compute write to faces 42–47 of a cube view overwrote faces 0–5. Reads and sampling of correctly populated faces passed. This layer requires the existing Intel graphics stack. It preserves the array, format, resolution and rendering settings.

## 适用范围 / Scope

- [写入槽识别](SkyCubeBridge.mm)用计算管线反射查找直接绑定的单个只写 Cube。仅在目标硬件和系统构建加载。创建管线时请求绑定信息会增加工作量，未评估其他应用的冷启动成本。
- [绑定处理](cube_write.h)仅对私有 RGBA16Float、单级、非零起始面的 Cube 视图启用。为写入槽创建同级、同起始面、六层的 2DArray 视图，指向原来的纹理存储。切回读取管线时恢复 Cube。无像素复制。
- 仅覆盖这里验证过的 Metal 计算编码器。参数缓冲区、读写混合、其他格式、其他驱动和商业游戏均未验证。驱动类名和行为可能随系统版本变化。

The layer intercepts the Intel compute encoder inside the selected process. It uses pipeline reflection to identify direct, single, write-only Cube bindings. For an eligible private, single-mip RGBA16Float view at a nonzero slice it passes a six-slice 2DArray sibling to the driver. Readers retain the original Cube. No pixel copy is involved. Argument buffers, read-write slots, other formats, other drivers and commercial games have not been verified.

## 系统桥实测 / Host integration

13900 的实验系统桥已接入本模块。正常启动原版 Godot 4.3 即可生效，未给应用设置加载库的环境变量。下面是[独立一轮的三视角结果](system.csv)。Forward+ 保留原有反射数组、8 层粗糙度和 MSAA 设置值 2。

| UHD 770 · Forward+ | RGB 平均绝对差 / MAE | 差值超过 8 的像素 / Pixels over 8 | 引擎每帧 / Engine ms |
| --- | ---: | ---: | ---: |
| 旧系统桥 / Previous bridge | 7.360 | 688,143 | 17.69 |
| 新系统桥 / Integrated | 0.408 | 410 | 17.67 |
| 重开 / Relaunch | 0.406 | 293 | 17.70 |
| 单独停用 / Disabled | 7.360 | 688,222 | 17.71 |

系统桥只在目标驱动同步或异步编译的 Metal 源码同时出现 `texturecube` 和 `write` 时，开始为该进程后续计算管线请求绑定信息。源码匹配仅触发检查，实际替换仍需通过写入槽和纹理视图两项判定。只加载预编译库的程序无法触发这条路径。进程启动前设置 `XE_CUBE_WRITE_DISABLE=1` 可单独停用。系统桥与独立库会避免重复处理。公开构建不安装驱动，也不包含签装好的系统包。

[CubeSystemCheck](CubeSystemCheck.mm) 在普通计算后异步编译 Cube 写入着色器。13900 上两个编码器方法由 Intel 原驱动转到系统桥，切换前后各 16 个结果正确，未请求的反射仍为空。独显及停用对照均未切换。原生两种底图各 432 个样本、480 项绑定检查均无误。无新增 GPU 重置。

**创建管线的代价。** 对同一条已热身的普通计算管线，每组重复创建 192 次，取 9 组均值的中位数。3 次独立进程在触发前后分别为 20.76 → 25.40、7.14 → 8.91、20.94 → 25.68 微秒。停用时也出现过 7 和 20 微秒两档间的切换。该测量只涉及重复创建，不能推算为每帧开销。

The lab host links `CubeWrite.o` and calls `xeInstallCubeSourceHooks(Class)` on the Intel device class after its process exclusions and compiler hooks. It never enumerates devices during driver loading. The first runtime MSL source containing both `texturecube` and `write` enables binding reflection for subsequent compute pipelines in that process. Precompiled-only clients do not trigger it. Stock Godot needed no extra library. Repeated warm pipeline creation cost 1.8–4.7 µs more after activation in three runs. Controls also varied between runs. This measures creation time only. The build here does not install or distribute a system driver. The standalone option remains available for independent tests.

## 构建与退出 / Build and rollback

在本目录运行。只构建 x86_64 文件，产物在指定的新目录。独立库、供系统桥链接的目标文件和三个测试程序分别构建。使用这台开发机上的签名工具本地签名。

Build from this directory. The new output directory contains a locally signed Intel library, the host object and three independent probes.

```sh
out="$(mktemp -d)/build"
bash build.sh "$out"
```

仅在持有此配置并自行开发的程序中选择加载。普通使用者只需[反馈已有观察](https://github.com/Audrey-cn/MacField/issues/new?template=game-compatibility.yml)。保留停测保护，黑屏、卡死或新增 GPU 重置时立即停止。不要为运行测试修改签名策略、系统保护、全局环境变量或系统驱动包。

Use only with your own development software on the tested configuration. Keep existing holds in place. Stop immediately on a hang, lost display or new GPU reset. Keep signing policies, system protections, global environment and system bundles unchanged.

只给一次启动指定库。下面用仓内测试程序举例，每次单独运行并核对本轮前后 GPU 重置报告没有新增。退出该进程即可撤销。下次启动省略库，或在这次命令中加 `XE_CUBE_WRITE_DISABLE=1`。如果程序不允许加载本地库，保留其原有保护。

Use one command at a time, checking for new GPU reset reports before and after each run. Quit the process and omit the library on the next launch to roll back. A per-launch `XE_CUBE_WRITE_DISABLE=1` disables registration. Respect the host application's library policy.

```sh
env DYLD_INSERT_LIBRARIES="$out/MacFieldCube.dylib" "$out/SkyCubeArray" Intel --full
env DYLD_INSERT_LIBRARIES="$out/MacFieldCube.dylib" "$out/SkyCubeBindings" Intel
```

## 独立库实测 / Standalone results

[原生测试](SkyCubeArray.mm)对 256 × 256 的 8 个立方体、48 个面、9 级 mip 写入不同标记。每一级、每个面的中心各取一个样本。CubeArray 和 48 层 2DArray 两种底图的 Cube 写入都出现 432/432 个错误。启用后，两种底图的原面回读与数组采样分别为 0/432。直接写入、2DArray 视图、独立 Cube 读取与采样均通过。[绑定切换测试](SkyCubeBindings.mm)覆盖先绑定纹理、批量绑定、清槽、读写切换和四种创建入口，错误从 168/480 降到 0/480。RX 5700 XT 对照为 0 错误。

The full probe checks the center of each face at every mip. Both backing types went from 432/432 mismatches to zero for cube-view writes. Direct writes and independent reads passed. All 480 binding checks passed on both GPUs with the library loaded.

[Truck Town 同路线](../../../docs/CASES.md#truck-town)使用 Godot 4.3、MoltenVK 1.2.9 和原始项目。Forward+ 的反射数组开启，粗糙度分 8 层，MSAA 设置值为 2。每次启动独立进程，6 个检查点的视角、速度和位移相同。所有实测 GPU 重置报告增量为 0。

| UHD 770 · Forward+ | RGB 平均绝对差 / MAE | 差值超过 8 的像素 / Pixels over 8 | 引擎每帧 / Engine ms |
| --- | ---: | ---: | ---: |
| 原始 / Stock | 7.361 | 688,332 | 17.66 |
| 启用 / Enabled | 0.405 | 277 | 17.70 |
| 重开 / Relaunch | 0.406 | 257 | 17.70 |
| 关闭 / Disabled | 7.361 | 688,298 | 17.71 |

[逐次汇总](comparison.csv)中，Forward+ 对照同次测试的原始 RX 5700 XT，Mobile 对照原始 UHD 770 Mobile。每对三张 960 × 540 游戏内回读，任一 RGB 通道绝对差大于 8 计一个像素。色差取 `abs_rgb_sum / (3 × 960 × 540 × 3)`。阴影样本为车外图左上角起算的 x=676…702、y=254…266 区域均值。计时以 180 个引擎绘制间隔为准，未测屏幕显示帧率。

[Measurements](comparison.csv) compare three 960 × 540 in-game readbacks per pair. Forward+ uses stock RX 5700 XT as the reference, Mobile uses stock UHD 770 Mobile. A pixel counts once if any channel differs by more than eight. Timings cover 180 engine draw intervals. Displayed FPS was not measured. GPU reset reports did not increase.
