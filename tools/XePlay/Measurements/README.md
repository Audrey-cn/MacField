# XePlay 实际呈现帧率 / Displayed frame rate

在仓库根目录用 Python 3.9+ 复算[实测汇总](observations.json)，或比较两份本地记录。
Run from the repository root with Python 3.9+ to recompute the [measured aggregates](observations.json) or compare two local recordings.

```sh
python3 -B tools/XePlay/Measurements/compare.py
python3 -B tools/XePlay/Measurements/compare.py direct.json candidate.json
```

每次提交按顺序保留一条记录。示例只展示一帧。用 drawable 的呈现回调时间，单位纳秒。零表示回调给出零时间，缺回调用 null。只把两次连续健康检查之间、全程有焦点且游戏存活的帧标为 eligible。排除预热帧。

Keep one entry per submission in order. This example shows one frame. Use drawable presentation time in nanoseconds. Zero means a callback with zero time and null means a missing callback. Mark frames eligible only between consecutive healthy checks with uninterrupted focus and a live game. Exclude warm-up.

```json
{"frames":[{"eligible":true,"presented_ns":123456789}]}
```

每段共同有效区间取双方都有正时间的首尾帧。各自统计相邻正时间之间的间隔，漏显仍计入耗时。每侧至少 30 个间隔，覆盖率至少 50%。P95 和 P99 取最近秩。合并 FPS 用总间隔数除以总秒数。

Within each contiguous common eligible span, use the first and last frames with positive times on both sides. Count gaps between successive positive times separately, retaining elapsed time across misses. Each side needs at least 30 intervals and 50% coverage. P95 and P99 use nearest rank. Pooled FPS divides total intervals by total seconds.

## UHD 770 · macOS 26 (25G342)

同一 [C-SDL-Snake](https://github.com/nullstare/C-SDL-Snake/tree/f11ef7964b4b33213c016ca981065b992ca0c359) 场景按常用、ICB、ICB、常用顺序启动。第 30 帧起输入相同按键，每 30 帧检查一次。3,157 次回调中 5 次时间为零，缺失 0 次。每侧配对后共 1,348 个间隔。常用 48.30 FPS，ICB 47.30 FPS，低 2.07%。常用模式仍为默认。

The same Snake scene ran in direct, ICB, ICB, direct order with identical input from frame 30 and checks every 30 frames. Of 3,157 callbacks, five reported zero time and none were missing. Each mode contributed 1,348 paired intervals. Direct reached 48.30 FPS and ICB 47.30 FPS, down 2.07%. Direct remains the default.

计时关闭像素回读。另测 35 张游戏回读均通过逐格检查。ICB 的 9 组输入与呈现纹理共 5,308,416 像素，颜色和透明度完全一致。公开汇总可复算帧率，分位数来自原始测量。结论限此场景。ICB 初始化和同步验证有成本，呈现缓冲的 GPU 时间只覆盖部分工作。

Timing used no pixel readback. In separate checks, all 35 game readbacks passed cell verification. Nine ICB input and presentation texture comparisons matched color and alpha across 5,308,416 pixels. The aggregates reproduce FPS and retain measured percentiles. Results cover this scene only. ICB initialization and synchronous checks cost time. Presenting buffer GPU time covers only part of the work.
