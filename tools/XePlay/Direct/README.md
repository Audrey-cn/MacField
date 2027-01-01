# XePlay Direct

仅限 Intel x86_64 macOS 26 构建 25G342，使用普通账号和 Python 3.9 以上版本。只运行可信的本地 Windows 程序。Wine 前缀独立，程序仍可访问用户文件。
Use a regular account on Intel x86_64 macOS 26 build 25G342 with Python 3.9 or newer. Run trusted local Windows programs only. The Wine prefix is separate, but programs can still access user files.

## 安装 / Install

从仓库根目录执行。将三个变量设为真实绝对路径，可用 `pwd -P` 获取。版本由操作者核对。
Run from the repository root. Set the three variables to canonical absolute paths using `pwd -P` and verify the versions yourself.

- `wine` 指向 Wine 11.23 解包后的 `Wine Devel.app/Contents/Resources/wine`，包含 `bin` 和 `lib`。Use the unpacked Wine 11.23 root containing `bin` and `lib`.
- `dxmt` 指向 DXMT 0.81 解包后的 `v0.81`。Use the unpacked DXMT 0.81 release directory.
- `build` 指向 [Compatibility/build.sh](../Compatibility/build.sh) 的输出目录。Use the separate build output containing `winemac.so` and `winemetal.so`.

```sh
tools/XePlay/Direct/install.sh "$wine" "$dxmt" "$build"
x="$HOME/Library/Application Support/XePlay Direct/xeplay"
"$x" status
"$x" run "/absolute/path/Game.exe"
```

安装复制 Wine 并在副本中替换模块。目标已存在时停止。启动时使用游戏所在目录，首次运行可能需要初始化前缀。
Installation copies Wine and replaces modules in the copy. An existing destination stops installation. The game runs from its own directory. First launch may initialize the prefix.

## 控制与回退 / Controls and rollback

- `"$x" mode off` 暂停新启动，`"$x" mode direct` 恢复。Disable new launches or re-enable Direct.
- 每次启动打印独立日志目录。只分享核对过的 `session.json`，原始日志可能含私人路径。运行中结束时间和退出码为 `null`。 Each launch prints its own log directory. Share only a reviewed `session.json`. Raw logs may contain private paths. End time and exit code are `null` during a run.
- `gpuRestartDelta` 统计本次新增报告，`null` 表示无法读取。遇到黑屏、卡死或 GPU 重置立即停止。The delta counts new reports. A null value means the count is unavailable. Stop on a blank screen, freeze or GPU reset.
- 退出游戏并确认 Wine 已结束后执行 `"$x" rollback`，输入 `ROLLBACK`。整套安装连同前缀和日志移至打印的备份路径。原位置空闲时可将该目录移回。After Wine exits, run rollback and type `ROLLBACK`. The printed backup holds the entire installation, prefix and logs. Move it back only if the original location is vacant.

## 有窗口的程序 / Windowed programs

在登录桌面打开 [XePlay Direct.app](../App/)。Wine 11.23 [检查图形会话权限](https://github.com/wine-mirror/wine/blob/wine-11.23/dlls/winemac.drv/macdrv_main.c#L424-L426)。同一可执行文件在 SSH 后台会话可能报缺少图形驱动。先查看 `session.json` 的 `graphicsAccess`，本次实测后台为 false，桌面为 true。未知时为 null。离屏程序可以在后台运行。

Start windowed programs from [XePlay Direct.app](../App/) on the logged-in desktop. Wine checks the session graphics flag. A background SSH session can report a missing driver even when the module is installed. Check `graphicsAccess` in the local session record. We observed false in the background and true in the desktop session. Unknown is null. The offscreen test worked in the background.
