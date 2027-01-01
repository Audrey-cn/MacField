# MacField 排障指南

第一阶段聚焦 Intel 机型上的 macOS 26 Tahoe。macOS 15 仅作历史对照，ARM 是下一阶段方向。矩阵结论只适用于对应硬件、系统构建和引导配置。

## CLI

在项目根目录用 Python 3 运行，替换示例路径。脚本只读本地文件。

```sh
python3 -B scripts/macfield.py --matrix
python3 -B scripts/macfield.py --symptom boot
python3 -B scripts/macfield.py --boot-stage kernel --efi ./backup/EFI
python3 -B scripts/macfield.py --report diagnostic.zip --symptom wake --json
python3 -B scripts/macfield.py --before before.zip --report fault.zip --recheck retest.zip
```

## 症状

记录冷启或唤醒、最近改动、最后可见画面及停留时间。固件也无画面时先查供电、线缆和输入源。缺 OpenCore 菜单时核对启动盘，缺系统卷时从救援盘只读检查 APFS。卡在进度条时保留启动日志。阶段不明先暂停写入和反复重启。

<a id="gpu-reports"></a>

## 已有 GPU 重置报告 / Existing GPU reports

用 [macfield_gpu.py](../scripts/macfield_gpu.py) 只读分析现有的 UHD 770、25G342 报告。按观察结果分组，输出不含原始寄存器值或文件名。一次停顿可产生多份报告，重复输入同一文件会重复计数。不要为了收集样本触发故障。

```sh
python3 -B scripts/macfield_gpu.py --json ./reports/*.gpuRestart
```

`render` 和 `copy` 分别对应渲染、复制引擎。`stopped` 表示报告标记挂起，`idle` 表示采样时空闲，`insufficient` 表示证据不足。已有一次事故的 16 份报告中，1 份标记渲染挂起，15 份渲染空闲，复制引擎均空闲。这批记录无法定位复制等待的生产者。

若两边均为 `idle`，仍要看 `renderProgress`。`idle-tail-returned-later-stamp-outstanding` 表示渲染队列的头尾相等，队尾完成指令与已返回值相符，同槽仍有后续提交未返回。已在同一次停顿的两份报告上核对。保留现场，停止复测。报告无法确定应用归属或哪条指令出了问题。

If both rings are idle, check `renderProgress`. The outstanding-stamp result ties the last completion packet at the sampled tail to the returned value. The same slot still has a later submission outstanding. Two reports from one incident matched. Preserve the reports and stop testing. This observation cannot identify the responsible app or instruction.

解析器同时识别原版与缓存修正版的写戳指令。核对报告中的两份命令副本和完整指令对，混用两个版本的控制字会返回 `insufficient`。新版格式用离线样例验证。

The parser recognizes both the original and revised cache flush sequences. It compares both command dumps and checks both control words together. Mixed control words return `insufficient`. The revised format has been checked with offline examples.

This offline parser groups local UHD 770 reports on 25G342. Counts refer to input files, including duplicates. A stopped flag reflects the report wording. An idle sample does not establish continued health. An insufficient field needs more evidence. Share only a reviewed summary. Keep original reports local and never reproduce a hang for this check.

## 匿名报告

本地读取 XeControl 诊断 ZIP 或 Report.json。分享前只摘录必要字段，遮住序列号、UUID、账号、路径和网络地址。Agent 先读 `scope`、`os`、`missing` 和 `routes`。`findings` 是线索，空列表不能证明正常。列出已证事实、缺口、可逆动作、停止条件和恢复步骤。

## EFI 检查结果

单个 plist 只查设置，完整 EFI 副本还查启用的驱动、扩展和 ACPI 文件。遇到保护提示先停测。冲突或缺项先核对内核版本、启用状态和依赖顺序。副本与加载记录不符时核实备份来源。同名文件可能不同，`bootSource=unverified` 表示启动来源待核实。

## 真实现场验证

先验证独立救援盘能启动，保留原 EFI。每次只改一项，同机复测并记录实际启动盘。睡醒后逐项检查画面、首键、声音、联网和读盘。异常时恢复原配置，读回核对并重新启动。
