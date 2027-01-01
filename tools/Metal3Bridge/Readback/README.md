# Metal 读回与批量导出 / Metal readback and batch export

## 4K 图片导出与 Blender / Image export and Blender

[导出程序](Export.mm)为静态图片生成新的 8 位 sRGB PNG 校样。选择 `color` 略增对比度和饱和度，或选 `mono` 输出灰度样张。最长边 8192，总计不超过 1677 万像素。保留原图，文件名要互异，已有目标不会覆盖。校样不保留 HDR、高位深、全部元数据或原色彩空间。

[Export](Export.mm) creates new 8-bit sRGB PNG proofs. Use `color` for a small contrast and saturation adjustment or `mono` for grayscale. Use distinct filenames, single still images up to 8,192 pixels per side and 16,777,216 pixels total. Existing files are never overwritten. Keep the originals for HDR, bit depth, metadata and the original color space.

从本目录构建。Build from this directory.

```sh
xcrun clang++ -O2 -std=c++17 -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=14.0 \
  Export.mm -framework Foundation -framework Metal -framework IOKit -framework CoreImage \
  -framework CoreGraphics -framework ImageIO -o mf-export
./mf-export auto color ./proofs ./frame-01.png ./frame-02.png
```

`auto` 在匹配的 UHD 770（8086:a780 rev 04）上把 Core Image 调色和读回放在同一个命令缓冲区。两块输出内存轮换使用，每块必须等上一张 PNG 写完才能再次写入。其余设备及 `legacy` 使用两次提交和顺序编码。`verify` 在匹配机器上逐字节对照两条路径。批量失败时会保留已完成的文件。

On the matching UHD 770, `auto` combines Core Image rendering and readback in one command buffer. Two output slots let PNG encoding overlap with later frames. Each slot waits for its previous write to finish. Other devices and `legacy` use separate submissions and serial encoding. On matching hardware `verify` checks both pixel buffers byte for byte. Earlier files remain if a batch fails.

[Blender 脚本](mf_blender.py)可从当前工程按帧导出 PNG，然后一次处理至多 128 张图。选择单视图 PNG、禁用合成器文件输出节点，目标目录必须是新目录。下面用 Blender 出厂场景演示。它会还原当前帧和输出设置。原图在 `originals`，校样在 `graded`。脚本不会注册常驻插件。

[Blender script](mf_blender.py) renders the requested frame range to `originals` and processes groups of up to 128 files into `graded`. Use single-view PNG, no compositor File Output nodes and a new output directory. The example uses Blender’s factory scene. The script restores the current frame and output settings and does not register an add-on.

```sh
blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
  --python "$PWD/mf_blender.py" -- "$PWD/mf-export" auto color "$PWD/proof-run" 1 6
```

13900 · 25G342 · Blender 4.2.5 Workbench。对同一组六张 4K 图交叉运行八批。单批从解码到最后一张 PNG 写完的中位数从 2267.264 降到 1498.170 毫秒，输出文件逐字节相同。计时包含并行编码，未计入 Blender 渲染和导出程序启动。另测 12 帧 1080p、Chrome 本地网页截图和三种边界尺寸。

Across eight alternating batches of six 4K Workbench frames on this machine, median time from decode to final PNG write fell from 2267.264 to 1498.170 ms. Output files matched byte for byte. This includes overlapped encoding and excludes Blender rendering and process launch. The browser test processed an exported screenshot.

## 小块读回 / Small Metal readbacks

将 [Readback.mm](Readback.mm) 和 [Readback.h](Readback.h) 加入启用 ARC 的 ObjC++ 项目，保留相邻的 [PCI 识别头文件](../CompilerBridge/xe_pci.hpp)。链接 Foundation、Metal、IOKit。应用在结束渲染编码后、提交前，显式调用 `readback::texture` 或 `readback::buffer`。函数在同一个命令缓冲区内创建并结束 blit 编码器。调用者负责同步和源、目标寿命。使用无保留引用的命令时也要持有资源至完成。

Add the two files to an ARC-enabled Objective-C++ project, retain the sibling PCI header and link Foundation, Metal and IOKit. Call the helper after ending the render encoder and before committing. Each call opens and closes its own blit encoder on the supplied command buffer. The caller manages synchronization and keeps both resources alive through completion, including with unretained commands.

```cpp
auto route = readback::texture(command, color, output, 64, color.width * 4);
if (route == readback::Route::rejected) {
    // Handle the invalid request or unsupported format in the caller.
}
```

仅在 macOS 26 的 25G342 构建和唯一匹配的 UHD 770（8086:a780，修订 04）上启用中转。小于等于 128 KiB 的受跟踪私有缓冲区到共享缓冲区复制要求两端偏移均对齐到 64 字节。纹理支持完整的二维 RGBA8/BGRA8 Unorm 和 sRGB，紧密行距，目标为受跟踪的私有或共享缓冲区。仅允许受跟踪的 placement heap 纹理写入共享缓冲区。其他受支持的复制走 `direct`。无效范围和不支持的格式返回 `rejected`，不编码。

Staging is limited to one matching UHD 770 (8086:a780 rev 04) on macOS 26 build 25G342. Tracked private-to-shared buffer copies must be at most 128 KiB and aligned to 64 bytes at both ends. Full private 2D RGBA8/BGRA8 Unorm or sRGB textures require packed rows, the same size limit and an aligned tracked private or shared destination. Only tracked placement-heap textures may use staging from a heap, and only to shared buffers. Other supported copies return `direct`. Invalid ranges and unsupported formats return `rejected` without encoding.

每次中转独占一个私有缓冲区，在偏移 4 处写入再复制到目标。成功完成后最多保留四个空闲缓冲区。内存压力警告或严重事件清空缓存，恢复后也丢弃跨越该事件的借用。应用侧调用不安装驱动或改写方法。回退时恢复原生 blit 调用。

Each staged copy uses exclusive private storage at offset 4. Successful completion can return it to a four-slot idle cache. Warning or critical pressure clears the cache and invalidates outstanding leases even after recovery. The helper changes no driver or method. Restore the original blit calls to revert.

## 实机验证 / Hardware check

在本目录编译。普通实验驱动已启用自动回读时，下面的环境变量只对测试进程关闭该路径。遇到重置或超时立即停止。双队列验证逐像素比较、保护区、四槽上限、非对齐和填充行回退及越界拒绝。对照编译仅供开发机验证，在编译命令中改用 `-arch arm64 -DREADBACK_CONTROL`，选择默认设备。

Build here. The process-local variable disables automatic routing in the installed experimental driver for this run. Stop on reset or timeout. The two-queue check covers pixels, guard bytes, the four-slot limit, unaligned and padded fallback, and range rejection. For a development-only comparison, replace the architecture flag with `-arch arm64 -DREADBACK_CONTROL` to select the default GPU.

```sh
xcrun clang++ -std=c++17 -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=26.0 \
  -arch x86_64 Readback.mm verify.mm -framework Foundation -framework Metal -framework IOKit -o /tmp/mf-readback
XE_READBACK_SYNC_DISABLE=1 /tmp/mf-readback
```

## 13900 实测 / Hardware results

25G342，独立进程按原生、库、库、原生的顺序运行，每次 3 帧预热、20 帧计时。12 次启动共 276 帧，逐像素检查全部通过，每步 GPU 重置增量为零。两边都关闭了已装驱动的自动读回。下表为每侧 40 帧合并后的中位耗时，正值表示变慢。

On the same UHD 770, each workload ran in four processes in native, library, library, native order. Each used three warmups and 20 measured frames. Automatic routing in the installed driver was disabled for both modes. All 276 pixel checks passed with no new GPU resets. These are pooled medians of 40 frames per side. Positive changes mean slower.

| 路径 / Copy | Native µs | Library µs | Change |
| --- | ---: | ---: | ---: |
| 64×32 RGBA8, direct | 324.605 | 260.394 | −19.78% |
| 64×32 via private buffer | 282.494 | 286.130 | +1.29% |
| 512×512, direct fallback | 424.255 | 430.010 | +1.36% |

先在 8 KiB 直读场景试用。分段复制和大图都未测出增益。不能从小块耗时推算游戏帧率。双队列独立校验另通过 458,752 像素、9,984 字节保护区，分配 8 次、复用 4 次、原生回退 2 次、拒绝 2 次。未在日用机制造整机内存压力。

Start with the 8 KiB direct case. Staged and large transfers showed no gain. These timings cannot predict game FPS. A separate two-queue check verified 458,752 pixels and 9,984 guard bytes with eight allocations, four reuses, two fallbacks and two rejected requests. System-wide pressure was not induced.

[逐帧数据 / Measurements](measurements.json) · [重新计时 / Rerun](Timing.md)

```sh
python3 -B summarize.py
# Or supply the matching native and library JSONL files from timing.mm.
python3 -B summarize.py native.jsonl library.jsonl
```
