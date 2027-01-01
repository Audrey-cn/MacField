# 相机复位对照 / Camera restoration

两组场景都在本地生成几何和材质。历史对照使用原生 Apple Silicon，Blender 4.5.17 Workbench 与 Godot 4.3 Vulkan Mobile、Forward+ 各独立启动两次。每轮相机移动后画面改变，复位后 RGB 像素与首张一致。结果只覆盖各自的场景和后端。保留 Intel 停测，遇到黑屏或重置立即停止。

Both scenes generate their geometry and materials locally. The native Apple Silicon reference used Blender 4.5.17 Workbench and Godot 4.3 Vulkan in Mobile and Forward+ modes, with two launches per configuration. The moved view differed and the restored RGB pixels matched the first view within each run. These checks cover only the selected scene and backend. Keep Intel testing paused. Stop on a blank screen or reset.

## 原生 Apple Silicon / Native Apple Silicon

从本目录执行。Blender 脚本也接受 4.2.5，启动时会拒绝 Intel 和 Rosetta。Godot 的透明主窗口使用独立的 SubViewport，输出第 10、19、30 帧。每种模式使用独立目录。

Run from this directory. The Blender script also accepts 4.2.5 and rejects Intel and Rosetta. Godot renders to a separate SubViewport behind a transparent window and captures frames 10, 19 and 30. Use a fresh directory for each mode.

```sh
(
  set -e
  test "$(uname -sm)" = "Darwin arm64"
  out=$(mktemp -d)
  echo "$out"
  /Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
    --python-exit-code 1 --python metal_blender_scene.py -- "$out/blender"
  for method in mobile forward_plus; do
    mkdir "$out/$method"
    /Applications/Godot.app/Contents/MacOS/Godot --path "$PWD/GodotTransparent" \
      --rendering-driver vulkan --rendering-method "$method" --audio-driver Dummy \
      --disable-vsync --quit-after 180 -- --out="$out/$method"
  done
)
```

## 离线核对 / Offline comparison

将 `out` 设为上一步打印的目录或已有结果目录。用带 Pillow 的 Python 3 比较解码后的 RGB，避免 PNG 元数据影响判断。每组应显示 `True True`。只分享比较结果。

Set `out` to the printed directory or an existing set of captures. Use Python 3 with Pillow to compare decoded RGB pixels independently of PNG metadata. Expect `True True` for each group. Share only the comparison results.

```sh
python3 -B - "$out" <<'PY'
from pathlib import Path
import sys
from PIL import Image

root = Path(sys.argv[1])
for name in ("blender", "mobile", "forward_plus"):
    dial = name == "blender"
    stages = ("01", "02", "03") if dial else ("initial", "moved", "restored")
    size = (1280, 960) if dial else (800, 480)
    pixels = []
    for stage in stages:
        with Image.open(root / name / (stage + ".png")) as image:
            if image.size != size:
                raise SystemExit("Unexpected image dimensions")
            pixels.append(image.convert("RGB").tobytes())
    first, moved, restored = pixels
    print(name, first != moved, first == restored)
PY
```
