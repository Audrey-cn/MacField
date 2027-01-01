# 三角形索引压缩 / Triangle index compaction

`DrawRange.hpp` 和 `DrawRange.mm` 提供可选的 Metal 计算步骤。按原顺序把连续绘制范围转换成 32 位索引和一组间接参数。单线程执行，适用于小批次验证。只生成数据，无渲染或 ICB 操作。

Compile `DrawRange.mm` with ARC and include `DrawRange.hpp` to opt in. A single Metal thread converts a contiguous range of draws into ordered 32-bit indices and one indirect argument record. This is for small batches. It only computes data, with no rendering or ICB operations.

## 检查 / Check

macOS 13+，Xcode 命令行工具。默认选择唯一匹配的 UHD 770（8086:a780 修订 04），Apple 芯片对照加 `--control`。只在可运行 GPU 测试的窗口执行。检查前后重置记录，遇到失败、超时或重置立即停止。保持[现有停测限制](../../../docs/CASES.md#z690-hold)。

Use macOS 13+ and Xcode Command Line Tools. The default requires one matching UHD 770 (8086:a780 revision 04). Use `--control` for Apple silicon. Check for new GPU restart reports before and after the run. Stop on failure, timeout or reset. Keep [existing holds](../../../docs/CASES.md#z690-hold) in place.

```sh
cd tools/Metal3Bridge/DrawRange
out=$(mktemp -d) || exit 1
xcrun clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=13.0 Check.mm DrawRange.mm \
  -framework Foundation -framework Metal -framework IOKit -o "$out/DrawRange" || exit 1
"$out/DrawRange"
```

JSON 中 `pass=true` 表示 14 项均通过。包含范围、空绘制、最大合法索引、溢出、无效参数、保护区及主机侧容量检查。用完删除临时程序。

Expect `pass=true` and 14 cases in JSON. The checker covers range bounds, empty draws, the largest valid index, overflow, invalid arguments, guard words and host-side buffer limits. Remove the temporary executable afterwards.

## 接口 / Contract

先用 `drawrange::pipeline(device)` 创建状态，再将它和同设备的普通保留引用命令缓冲区传给 `drawrange::encode`。传入 1–4096 个槽位和以下四个切片。偏移按字节计，缓冲区需启用资源跟踪。输出各用独立存储，避免堆别名。提交前后由调用方管理同步。

Create the state with `drawrange::pipeline(device)`. Pass it to `drawrange::encode` with a retained-reference command buffer on the same device, 1–4096 slots and four tracked slices. Offsets are in bytes. Use separate storage for each output, including heap allocations. The caller manages synchronization.

| 切片 / Slice | 起始对齐 / Alignment | 最少剩余字节 / Minimum remaining bytes |
| --- | --- | --- |
| input | 16 | slots × 32 |
| range | 4 | 8 |
| result | 4 | 56 |
| indices | 4 | slots × 256 × 4 |

输入每槽前四个无符号 32 位字依次为顶点数、实例数、首顶点、首实例，后四字忽略。范围为起点和长度。顶点数或实例数为零时跳过。有效绘制要求顶点数是 3 的倍数且最多 256，实例数为 1，首实例为 0，末顶点不发生 32 位回绕。

Each slot begins with four unsigned 32-bit words in order: vertex count, instance count, first vertex, base instance. The remaining four words are ignored. The range is a start and length. Zero vertices or instances skip the slot. Active draws require a multiple of three vertices up to 256, one instance, base instance zero and no 32-bit wrap at the last vertex.

`encode` 返回 true 仅表示编码完成。命令成功完成并同步后读取结果。前五字为 `MTLDrawIndexedPrimitivesIndirectArguments`，第六字为状态。1 表示接受（含空范围），2 表示范围越界，3 表示绘制无效。拒绝时索引计数为零，忽略所有暂存索引。状态 3 的后八字记录失败槽、上限、四个输入字、顶点数余数和最大允许首顶点。

A true return only confirms encoding. Read results after successful completion and synchronization. The first five words hold `MTLDrawIndexedPrimitivesIndirectArguments`, followed by status. 1 accepts even an empty range, 2 rejects the range, 3 rejects a draw. Rejection publishes zero indices. Discard all scratch indices. Only status 3 writes the last eight words: failed slot, cap, four input words, vertex count modulo three and largest permitted first vertex.

使用前另行检查所有索引是否落在实际顶点缓冲区内。只适合共享绘制状态且不依赖绘制边界、图元编号或实例语义的着色器。

Before any use, independently check every index against the actual vertex buffers. Only combine draws with shared state and shaders independent of draw boundaries, primitive IDs and instance semantics.
