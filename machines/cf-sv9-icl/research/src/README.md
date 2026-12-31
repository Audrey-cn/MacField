# CF-SV9 驱动源码 / Driver sources

此处收录 CF-SV9 研究时的源码快照。版本指向实测记录或上游构建说明，未逐个核对全部文件与上游提交。原始版权声明随源码保留，各项目按自己的许可分发。

These snapshots document the CF-SV9 driver work. References identify the tested versions or upstream build instructions. Individual files may differ from those revisions. Each project retains its own notices and license.

| 项目 / Project | 版本参考 / Reference | 许可 / License |
| --- | --- | --- |
| [IntelSSTDMIC](IntelSSTDMIC/) | [1.0.4 · main 552b9a8](https://github.com/qqaoshi888/IntelSSTDMIC/tree/552b9a8) | [BSD-3-Clause](IntelSSTDMIC/LICENSE) |
| [Lilu SDK](Lilu/) | [1.7.2](https://github.com/acidanthera/Lilu/tree/1.7.2) | [Lilu](Lilu/LICENSE.txt) · [HDE](Lilu/LICENSE-HDE.txt) · [Capstone](Lilu/Headers/capstone/LICENSE.TXT) |
| [MacKernelSDK](MacKernelSDK/) | [itlwm 构建参考 / Build reference](https://github.com/acidanthera/MacKernelSDK/tree/3f750085caa17ec3a7880f11c11bf4f48cd6a164) | [APSL 2.0](MacKernelSDK/LICENSE.txt) |
| [itlwm](itlwm/) | [2.4.0 · Sequoia alpha 7204c69](https://github.com/laobamac/itlwm/tree/7204c69) | [GPL v2](itlwm/LICENSE) · [Firmware notice](itlwm/iwlwifi-firmware-license) |

[Capstone 3.0.5](https://github.com/capstone-engine/capstone/tree/3.0.5/include) 的十份头文件与上游完全一致。HDE 许可取自 [Lilu 引用的 MinHook 版本](https://github.com/mumble-voip/minhook/blob/7d80cff1de5c87b404e7ac451757bfa77e5e82da/LICENSE.txt)。MacKernelSDK 的五份 UserNotification 文件也与上表提交一致。

The ten Capstone headers match upstream 3.0.5. The HDE license comes from the MinHook revision cited by Lilu. All five UserNotification files match the MacKernelSDK reference above.

## 公开版差异 / Publication changes

- [itlwm Info.plist](itlwm/itlwm/Info.plist) 清空了四组示例 SSID 和密码。 / Four example SSID and password pairs were cleared.
- 移除了 SOF 和 Wi-Fi 固件、预编译库、图片、安装和加载脚本、CI 工作流及项目网页。构建前须从上游另行准备固件和库。 / Firmware, prebuilt libraries, images, installation and loading scripts, CI workflow and the project website were omitted. Obtain the required firmware and libraries separately before building.
