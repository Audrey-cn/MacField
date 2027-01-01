# UHD 770 · Cube 写入修复 / Cube view writes

在 Z690、i9-13900、UHD 770（8086:a780 rev 04）、macOS 26 构建 25G342 上，计算着色器写入一个立方体视图时，本应落到第 42–47 面的数据覆盖了第 0–5 面。读取正确数据的原生 Cube 采样测试通过。兼容层保留原始天空反射数组、纹理格式、尺寸和画质设置。它依赖这台机器已有的 Intel 图形驱动和兼容组件。

On the tested system, a compute write to faces 42–47 of a cube view overwrote faces 0–5. Reads and sampling of correctly populated faces passed. This layer requires the existing Intel graphics stack. It preserves the array, format, resolution and rendering settings.

## 适用范围 / Scope

- [视图识别](SkyCubeBridge.mm)仅针对 25G342、A780 rev 04 及已验证的 Intel 驱动映像。首次创建私有、可写、单级、非零起始面的 RGBA16Float Cube 视图时才接入计算编码器。加载库、编译源码或创建管线都不会触发。
- [绑定处理](cube_write.h)从当前管线取实际特化的函数。只给直接绑定、单个、只写的 Cube 槽传入同一存储、同级、同起始面的六层 2DArray 视图。切回读取时还原 Cube。结果跟随管线对象缓存，包含无需修复的读取槽。没有像素复制。
- 支持先绑定纹理或先设置管线。调用 `newTextureViewWithDescriptor:` 时，只有该驱动继承了会抛出异常的 Metal 基类实现且符合修复条件，才转到带通道映射的等价入口。其他请求照旧处理。
- 依赖此版本的非公开驱动接口和编码器布局。驱动映像不匹配时不启用。参数缓冲区、读写混合、其他格式、其他驱动和商业游戏未验证。

The host links `CubeWrite.o` and calls `xeInstallCubeViewHooks(Class)` after its process exclusions. No device enumeration occurs inside the driver. The bridge checks the Intel image UUID, macOS build and PCI identity. It starts tracking bindings only after the first eligible private, writable, single-mip RGBA16Float Cube view at a nonzero face. The active pipeline's specialized function identifies direct, single, write-only slots. Reads keep the original Cube. No pixels are copied. The implementation depends on private driver interfaces and a specific encoder layout.

## 预编译着色器 / Precompiled shaders

两版测试库的 `reflectionForFunctionWithName:` 均返回空。测试中的函数常量能把同一名称、同一槽位从采样切到写入。按实际管线取函数反射后，离线库和运行时源码共用一条修复路径。普通计算不再承担上一版创建管线时额外请求绑定信息的开销。

| 13900 · UHD 770 | 旧桥错误数 | 新桥错误数 |
| --- | ---: | ---: |
| 文件加载，CubeArray 和 2DArray 底图各自的面回读与采样 | 各 432/432 | 各 0/432 |
| 内存加载，同步、异步、批量绑定、清槽和切换 | 168/480 | 0/480 |
| [同槽特化](CubeSpecial.mm)，采样 → 写入 → 采样 | 30/54 | 0/54 |

互换文件和内存加载方式后也通过。特化测试另外覆盖显式通道映射与纹理视图描述符，两种入口各 54 项正确。旧驱动的描述符入口曾使独立探针因未识别选择器退出。新版实测全程无新增 GPU 重置。

Both offline libraries returned nil for library-level reflection. Inspecting the specialized function at binding time covers both file and in-memory libraries, including a single slot alternating between sampling and writing. The same tests passed with the two loading methods exchanged. Only the affected descriptor is translated on the tested inherited stub.

**独显对照。** 首次使用 Metal 3.1 离线样本时，RX 5700 XT 面回读正确，采样却错了 360/432。单独回读方向向量发现，该卡从局部 `float3[6]` 表读出六个零向量。停用修复仍复现。改用等价算术得到 ±X、±Y、±Z 后，两卡都在原来的面中心采样，保持原检查数量。这只修正测试输入，没有改动 AMD 驱动。

**开销。** 普通进程不会为库或计算管线额外请求反射。预编译混合库中，三个进程在创建目标视图前后，普通管线创建耗时中位数为 21.21 → 21.17 微秒，停用对照为 21.04 → 21.19 微秒。触发后编码器仍有检查成本。故意多绑一张未使用的 Cube 时，每次编码为 2.31 → 2.68 微秒，停用时为 2.34 → 2.37 微秒。各进程取 31 组中位数，每组 48 次管线创建或 64 次编码。这是 CPU 提交前的计时。

The RX 5700 XT offline control used arithmetic unit directions after the local lookup table returned zero vectors. The same six face centers were sampled. A mixed library showed no consistent pipeline creation penalty. After activation, a synthetic extra unused Cube binding raised encoding time from 2.31 to 2.68 µs, compared with 2.34 to 2.37 µs with the fix disabled.

## 运行时实景对照 / Runtime scene

13900 的实验系统桥已接入本模块。正常启动原版 Godot 4.3 即可生效，未给应用设置加载库的环境变量。下表为[上一版系统桥的三视角结果](system.csv)。Forward+ 保留原有反射数组、8 层粗糙度和 MSAA 设置值 2。

| UHD 770 · Forward+ | RGB 平均绝对差 / MAE | 差值超过 8 的像素 / Pixels over 8 | 引擎每帧 / Engine ms |
| --- | ---: | ---: | ---: |
| 旧系统桥 / Previous bridge | 7.360 | 688,143 | 17.69 |
| 新系统桥 / Integrated | 0.408 | 410 | 17.67 |
| 重开 / Relaunch | 0.406 | 293 | 17.70 |
| 单独停用 / Disabled | 7.360 | 688,222 | 17.71 |

[检测程序](CubeSystemCheck.mm)确认普通计算和异步编译后两个编码器方法仍由 Intel 原驱动处理，创建符合条件的视图后才转到系统桥。三次普通计算各 16 项正确，未请求的管线反射仍为空。独显和停用对照保持原路径。程序启动前设置 `XE_CUBE_WRITE_DISABLE=1` 可停用本修复。

[本轮实景](precompiled.csv)独立复核同一驾驶路线，`previous` 是上一版系统桥，`preview` 为隔离候选，`fixed1` 和 `fixed2` 是新版系统桥直接运行。两次重开与独显的平均色差均为 0.406，引擎绘制为每帧 17.65 和 17.59 毫秒。Godot 用于验证运行时画质，预编译结果来自上方原生探针。

The original Godot scene checks runtime rendering quality. The native Metal probes separately verify offline libraries. The build here does not install or distribute a system driver. On a host with this module already active, launch the clients directly. Set `XE_CUBE_WRITE_DISABLE=1` before launch to disable it.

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

### 独立预编译验证 / Offline library probes

安装了 Xcode Metal Toolchain 的开发机可增加 `--metallib`，同时构建三个离线库和特化测试程序。以下命令用于已接入模块的测试机。保持逐项运行和重置检查。离线加载失败时客户端直接退出。

Build the optional fixtures with the Metal toolchain. Use these commands one at a time on a configured test host. Explicit library loads have no source fallback.

```sh
out="$(mktemp -d)/build"
bash build.sh "$out" --metallib
"$out/SkyCubeArray" Intel --full --metallib-url "$out/SkyCubeArray.metallib"
"$out/SkyCubeBindings" Intel --metallib-data "$out/SkyCubeBindings.metallib"
"$out/CubeSpecial" "$out/CubeSpecial.metallib"
"$out/CubeSystemCheck" Intel --cube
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
