# XeControl 2.52.0 · 138

在 macOS 14 或更新版本上使用完整 Xcode、Metal Toolchain 和 Python 3。保留同级的 `tools/Metal3Bridge`。在仓库根目录运行以下命令。

Build on macOS 14 or later with full Xcode, the Metal Toolchain and Python 3. Keep `tools/Metal3Bridge` alongside XeControl. Run from the repository root.

```sh
cd tools/XeControl
bash build.sh --dev
```

脚本按当前架构编译，在打印出的 `.cache/dev-*` 目录中生成本地签名的 `XeControl.app` 与 `xecontrol`。运行 `./xecontrol checkup --json` 可导出体检结果。公开开发版省略私仓更新器、CCS 解锁库和媒体辅助程序。硬件功能取决于设备及驱动。提交公开议题前请检查报告并移除个人信息。

The script builds for the host architecture and prints the `.cache/dev-*` directory containing the ad hoc signed `XeControl.app` and `xecontrol`. Run `./xecontrol checkup --json` there to export a checkup. This preview omits the private updater, CCS unlock library and media helpers. Hardware features depend on the device and drivers. Review reports and remove personal information before opening a public issue.

[MacField · Issues](https://github.com/Audrey-cn/MacField/issues)

## 界面与图标 / Interface and artwork

[多端互联](../../docs/media/connectivity-zh.png) · [图形与显示](../../docs/media/graphics-zh.png) · [本机概览](../../docs/media/overview-zh.png) · [Device Hub](../../docs/media/connectivity-en.png) · [Display controls](../../docs/media/graphics-en.png) · [System overview](../../docs/media/overview-en.png)

应用图标使用[玻璃版](Artwork/XeControl-A2.png)，16 点使用[扁平版](Artwork/XeControl-A1.png)。在此目录运行 `swift scripts/make-icon.swift` 可重新打包十种尺寸。菜单栏采用 [Journey.swift](Journey.swift) 中的单色滑轨，右上角显示状态。界面截图和动图使用示例数据。

The app uses the glass design, with a flatter mark for 16-point slots. Run `swift scripts/make-icon.swift` here to regenerate the ten icon representations. The menu bar draws a separate monochrome mark with a state indicator. Screenshots and animations use sample data.
