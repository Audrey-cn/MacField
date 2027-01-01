# D3D11 场景 / D3D11 scenes

在本目录用 Zig 0.14.1 构建。输出目录必须是空目录。每次复测使用新目录，以免覆盖已有结果。只使用自制着色器和几何图形。

Build here with Zig 0.14.1. Keep each run in a fresh directory. Both programs generate their own input and refuse to overwrite a prior output.

```sh
out=$(mktemp -d)
zig cc -target x86_64-windows-gnu -Os Board.c -o "$out/board.exe" -ld3d11 -ld3dcompiler_47 -ldxgi -ldxguid
zig cc -target x86_64-windows-gnu -Os Window.c -o "$out/sunset.exe" -ld3d11 -ld3dcompiler_47 -ldxgi -ldxguid -luser32
echo "$out"
```

在已登录桌面中用 [XePlay Direct](../) 逐个打开。查看日志中的 `window.out` 和 `session.json`。遇到失败、黑屏或重置立即停止。每次核对新增 GPU 重置报告为零。

Open one exe at a time with [XePlay Direct](../) in a logged-in desktop. Inspect `window.out` and `session.json`. Check for zero new GPU restart reports after each run. Stop on failure, a blank screen or a reset.

| 文件 / Program | UHD 770 · 25G342 |
| --- | --- |
| [board.exe](Board.c) | 8 × 128×96 RGBA8. GPU-written indirect arguments matched all 8 records. Zero pixel errors. Output `board.rgba` |
| [sunset.exe](Window.c) | 160×96 BGRA8 texture sampled at 2×. `window_visible=1`, `pixels=61440 wrong=0 black=0`, `present=00000000`. Output `sunset.bmp` |

```sh
cd "$out"
shasum -a 256 board.rgba sunset.bmp
```

| 参考文件 / Reference file | SHA-256 |
| --- | --- |
| board.rgba | `69f965b0af33e437220b0588c0545df6e97df1c66decd4cb00964712511d6dbb` |
| sunset.bmp | `05384755f35b676f4a39b7f3b0643777653feab16591ceebb95cb657e4c11de5` |

位图来自交换链后缓冲区，不含桌面内容。窗口标志与成功呈现不能证明物理屏幕可见。 The bitmap contains only the test backbuffer. Window flags and a successful Present cannot establish physical visibility.
