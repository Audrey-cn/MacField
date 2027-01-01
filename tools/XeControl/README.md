# XeControl 2.52.1 · 139 · Beta 1

[下载 / Download](https://github.com/Audrey-cn/MacField/releases/tag/xecontrol-v2.52.1-beta.1) · [测试说明与实机反馈 / Testing and feedback](BETA.md) · [贡献规则 / Contribution policy](../../CONTRIBUTING.md)

目标系统为 macOS 14 起。构建需要含 Icon Composer 的 Xcode 26 或更新版本、Metal Toolchain 和 Python 3.9+。保留同级的 `tools/Metal3Bridge`。在仓库根目录运行以下命令。

Targets macOS 14 or later. Build with Xcode 26 or later including Icon Composer, the Metal Toolchain and Python 3.9+. Keep `tools/Metal3Bridge` alongside XeControl. Run from the repository root.

```sh
cd tools/XeControl
bash build.sh --dev
```

脚本按当前架构编译，在打印出的 `.cache/dev-*` 目录中生成本地签名的 `XeControl.app` 与 `xecontrol`。运行 `./xecontrol checkup --json` 可导出体检结果。公开开发版省略私仓更新器、CCS 解锁库和媒体辅助程序。硬件功能取决于设备及驱动。提交公开议题前请检查报告并移除个人信息。

The script builds for the host architecture and prints the `.cache/dev-*` directory containing the ad hoc signed `XeControl.app` and `xecontrol`. Run `./xecontrol checkup --json` there to export a checkup. This preview omits the private updater, CCS unlock library and media helpers. Hardware features depend on the device and drivers. Review reports and remove personal information before opening a public issue.

[MacField · Issues](https://github.com/Audrey-cn/MacField/issues)

## Intel 增量编译 / Incremental Intel builds

只想检查界面或原生桥接代码时，在仓库根目录运行以下命令。首次构建后保留同一个缓存路径，每次编辑后重跑第二行。脚本按 `build.sh` 的源码列表编译主程序，目标为 Intel macOS 14。它不打包、签名、启动应用或提交 GPU 工作。安装包、着色器和 App Intents 元数据仍需上面的 Xcode 流程。

For an Intel compile and link check, run from the repository root. Reuse the cache by repeating the second line after edits. The output is a non-executable link check. Use the Xcode build above for an app, shaders and App Intents metadata.

```sh
cache="$(cd "$(mktemp -d)" && pwd -P)/dashboard"
python3 -IBS scripts/xe_incremental.py "$cache"
```

`rebuilt` 列出重编文件，`linked` 表示是否重新链接。更换工具链、迁移源码或缓存校验失败时，另建缓存。在临时副本中对照增量和全量产物可运行以下命令。

The JSON lists recompiled files and whether the link ran. Start a new cache after toolchain or checkout changes, or if output validation fails. To compare incremental and full builds byte for byte in a temporary copy, run

```sh
python3 -IBS tests/xe_workloads/dashboard_build.py --paired
```

## 界面与图标 / Interface and artwork

[多端互联](../../docs/media/connectivity-zh.png) · [图形与显示](../../docs/media/graphics-zh.png) · [本机概览](../../docs/media/overview-zh.png) · [Device Hub](../../docs/media/connectivity-en.png) · [Display controls](../../docs/media/graphics-en.png) · [System overview](../../docs/media/overview-en.png)

用 [Icon Composer 配置](Artwork/icon.json)和[玻璃版原画](Artwork/XeControl-A2.png)生成系统图标。菜单栏由 [Journey.swift](Journey.swift) 单独绘制单色滑轨。截图和动图使用示例数据。

The build compiles the glass artwork with Icon Composer settings. The menu bar draws a separate monochrome mark. Screenshots and animations use sample data.

## 构建测试包 / Build a test package

在本目录执行。第二条命令的输入目录取自第一条命令的最后一行。Intel 构建将两处 `arm64` 换成 `x86_64`。打包会解压并重新核对架构、签名和每个文件。

In this directory, use the output path printed by the first command. For Intel, replace both occurrences of `arm64` with `x86_64`. Packaging verifies the extracted architecture, signature and file contents.

```sh
bash build.sh --beta arm64
python3 -B scripts/package-beta.py --arch arm64 --input .cache/beta-arm64.EXAMPLE --output .cache/packages
```
