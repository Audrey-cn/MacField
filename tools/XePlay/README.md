# XePlay Direct

在 Intel macOS 上用独立 Wine 副本启动可信的 Windows x64 程序。Direct 修复了这套 DXMT 上采样器首次取值为零和窗口客户区不可见的问题。可暂停、回退，日志只留本机。界面按系统语言显示。

Run trusted Windows x64 programs on Intel macOS in a separate Wine installation. Direct addresses zero sampler IDs and hidden client surfaces on the tested DXMT stack. It supports pausing, rollback and local session logs.

| [启动器 / Launcher](App/) | [D3D11 采样回读 / Sampled backbuffer](Scene/) |
| --- | --- |
| ![XePlay Direct on Intel macOS](evidence/launcher.png) | ![Rendered sunset, 320 by 192](evidence/sunset.png) |

**实测范围 / Scope**　Z690、i9-13900、UHD 770 A780 rev 04、macOS 26 构建 25G342、Wine Devel 11.23、DXMT v0.81。测试机已有适配过的 Metal 驱动。这里提供应用源码，不包含或安装驱动、编译服务、游戏、Wine 或 DXMT 发行文件。只运行自己信任的程序，独立前缀仍能访问用户文件。

The tested machine already had an adapted Intel Metal driver. The app uses a separate Wine prefix and requires a working Metal stack. The source package installs no system drivers or compiler services and includes no games or Wine/DXMT distributions. A separate prefix still permits access to user files. Other systems and personal game libraries remain unverified.

## 从源码安装 / Build and install

使用普通用户、Python 3.9+、Xcode 命令行工具和 GNU Bison 3+。先按[兼容组件说明](Compatibility/)准备两份源码和两个对应的发行包。解包到本地，使用真实绝对路径。以下命令从 MacField 根目录一次执行一条，出错即停。

Use a regular account, Python 3.9+, Xcode command line tools and GNU Bison 3+. Prepare [sources and matching releases](Compatibility/) locally. Use absolute paths and a new output folder. Run from the MacField root, stopping on the first error.

| 环境变量 / Variable | 所指目录 / Directory |
| --- | --- |
| `WINE_SOURCE` | Clean Wine 11.23 source containing `configure` |
| `WINE_ROOT` | Unpacked `Wine Devel.app/Contents/Resources/wine` |
| `DXMT_SOURCE` | DXMT v0.81 source containing `src/winemetal` |
| `DXMT_RELEASE` | Unpacked `v0.81` containing `x86_64-unix` |
| `OUT_DIR` | New directory for the two local modules |

```sh
bash tools/XePlay/Compatibility/build.sh "$WINE_SOURCE" "$WINE_ROOT" "$DXMT_SOURCE" "$DXMT_RELEASE" "$OUT_DIR"
tools/XePlay/Direct/install.sh "$WINE_ROOT" "$DXMT_RELEASE" "$OUT_DIR"
tools/XePlay/App/build.sh "$HOME/Applications/XePlay Direct.app"
open "$HOME/Applications/XePlay Direct.app"
```

选择可信的本地 exe。首次初始化前缀可能稍慢。若已有其他 XePlay 安装，Direct 使用独立目录。遇到黑屏、卡死或新增 GPU 重置立即停测。保持[投屏和媒体保护](../../docs/CASES.md#z690-hold)。

Choose a trusted local exe. First launch initializes a new prefix. Other XePlay installations remain separate. Stop on a blank screen, freeze or GPU reset and keep [media and sharing holds](../../docs/CASES.md#z690-hold) in place.

## 验证与回退 / Check and roll back

- [自制验证场景 / Test scenes](Scene/)　回装后第二次运行与首次输出逐字节一致。八帧间接绘制与独立参考一致。窗口采样 61,440 像素全部匹配，Present 成功。图中为呈现前的应用回读。 Both scenes reproduced their output after restoration. The window image is a readback before presentation. Physical display visibility requires an observer.
- [本地日志、开关与回滚 / Local controls](Direct/)　测试中移回的 7,065 个运行目录文件逐一匹配，启动器签名复核通过。完整移除时先退出游戏和启动器，按说明保留运行目录，再移走用户应用目录中的 XePlay Direct.app。 All 7,065 runtime files matched after rollback and restoration. Quit the game and launcher, back up the runtime with the linked command and move XePlay Direct.app out of the user Applications folder.
- [独立的帧率实验 / Separate frame comparison](Measurements/)　早期同机游戏对照为常用 48.30 FPS、ICB 47.30 FPS。Direct 只提供常用模式。 The earlier game comparison found no gain from ICB. Those timings do not benchmark this standalone distribution.

[提交游戏实测 / Report a game result](https://github.com/Audrey-cn/MacField/issues/new?template=game-compatibility.yml)

一次日常游玩的观察就有用。已有上游反馈时附链接和这台机器的差异即可。对比帧率请注明分辨率、画质、场景和读数来源。Direct 的退出记录无法给出显示帧率。

One session is enough. If you reported it upstream, link that report and add what differs on this Mac. For FPS comparisons, specify resolution, preset, scene and measurement source. Direct’s exit log does not measure displayed FPS.

[来源与许可 / Sources and licensing](../../THIRD_PARTY.md)
