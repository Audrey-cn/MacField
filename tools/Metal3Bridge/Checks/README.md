# Metal 资源检查 / Metal resource checks

在 macOS 13 或更新版本上使用 Xcode 命令行工具。默认只选唯一的 Intel UHD 770（PCI 8086:a780，修订 04）。Apple 芯片对照请给每条命令加 `--control`。设备缺失、匹配不唯一或功能不足时退出码为 2。

Use Xcode Command Line Tools on macOS 13 or later. The default requires exactly one Intel UHD 770 (PCI 8086:a780, revision 04). Append `--control` to each command for an Apple silicon comparison. Exit 2 indicates an invalid option, unavailable or ambiguous device, or missing capability.

```sh
cd tools/Metal3Bridge/Checks
out=$(mktemp -d) || exit 1
for probe in ResourceIDLifetime BufferContract IndirectDraw; do
  xcrun clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=13.0 "$probe.mm" \
    -framework Foundation -framework Metal -framework IOKit -o "$out/$probe" || exit 1
done
```

逐条运行。后两项提交 GPU 工作，先确认测试窗口和重置记录。遇到失败、超时、黑屏或新增重置立即停止。保持[投屏和媒体限制](../../../docs/CASES.md#z690-hold)，结束后删除临时目录中的三个程序。

Run one check at a time. The last two submit GPU work. Check for new GPU restart reports before and after each run. Stop on failure, timeout, a blank display or a new reset. Keep [sharing and media holds](../../../docs/CASES.md#z690-hold) in place. Remove the three temporary executables after use.

| 命令 / Command | 通过条件 / Pass criteria |
| --- | --- |
| `"$out/ResourceIDLifetime"` | 仅编码参数，需 Tier 2。8 个线程读 16 轮纹理，检查存活期内 ID 稳定、唯一且与编码值一致。另用 `--prime` 先编码再读取。 / Tier 2, no submission. Eight workers check stable, unique live IDs against encoded values over 16 rounds. Use `--prime` separately to encode before the first read. |
| `"$out/BufferContract"` | 同一页对齐地址两次包装，6 次改写、12 次完整读回，每次包装恰好一次释放回调。 / Two wrappers over one page-aligned address, six rewrites, twelve full readbacks and exactly one deallocator call per wrapper. |
| `"$out/IndirectDraw"` | 直接绘制和 GPU 生成参数的 `indirectBuffer` 绘制各验证 256 像素，第二条带为空。 / Direct and compute-generated `indirectBuffer` draws each verify 256 pixels, including the empty second stripe. |
