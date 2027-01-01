# XePlay Direct.app

先完成 [Direct 安装](../Direct/README.md)。在 Intel macOS 26.0 及以上版本用 Xcode 命令行工具构建，游戏运行条件以 Direct 为准。应用按系统首选语言显示中文或英文。
Install [Direct](../Direct/README.md) first. Build with Xcode command line tools on macOS 26.0 or later. Direct determines which hosts can run games. The app uses Chinese or English according to the preferred language.

```sh
tools/XePlay/App/build.sh "$HOME/Applications/XePlay Direct.app"
open "$HOME/Applications/XePlay Direct.app"
```

也可传入输出目录。构建生成临时签名的 x86_64 应用，已有同名应用时停止。选择可信的本地 .exe，退出后查看退出码和新增 GPU 重置报告数。暂停只影响后续启动。回退说明提供终端命令。
You can also pass an output directory. The build creates an ad hoc signed x86_64 app and refuses to overwrite an existing app. Choose a trusted local .exe. After exit, review the exit code and new GPU restart reports. Pausing affects future launches. Rollback instructions include the Terminal command.

在已登录的桌面会话检查布局和当前模式。可加 `--snapshot`，在 Direct 的日志目录新建 `launcher.png`。
Check the layout and current mode in a logged-in desktop session. Optionally add `--snapshot` to create `launcher.png` in the Direct logs directory.

```sh
"$HOME/Applications/XePlay Direct.app/Contents/MacOS/XePlayDirect" --check-ui
```
