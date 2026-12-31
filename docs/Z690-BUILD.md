# Z690 驱动构建与核验

参考组合为 ASRock Z690-C/ac、i9-13900、UHD 770 和 macOS 26。先核对主板修订、BIOS、实际 PCI 路径和内核版本。公开模板只供比对，个人身份和可启动 EFI 由使用者在本地维护。

若当前检出提供 `scripts/build-z690.py`、`scripts/verify-z690.py` 和配套清单，按清单准备完整 Xcode、指定提交的 WhateverXe、MacKernelSDK、Lilu 本地仓库及合法取得的固件。缺少任一输入时停止构建，保留原驱动。参考补丁与实验补丁不要叠加。

```sh
python3 scripts/verify-z690.py
python3 scripts/build-z690.py --whateverxe "$WEX_REPO" --sdk "$MACKERNELSDK_REPO" \
  --lilu "$LILU_REPO" --firmware "$FIRMWARE_DIR" --out "$PRIVATE_BUILD"
python3 scripts/verify-z690.py --kext "$PRIVATE_BUILD/source/build/WhateverXe.kext"
```

变量指向本地输入目录，输出使用仓库外尚不存在的私有目录。固件、生成头和构建产物均留在本地。检查 Info.plist 和可执行文件，重编差异由验证器判定。旧版与增强版均曾报告 0.9.0，版本号无法区分功能。

验证通过后仅在私有副本核对驱动顺序和互斥关系。参见 [EFI 回退](EFI-ROLLBACK.md)。若启动后加载标识不符，恢复已验证的组合。驱动匹配无法证明睡醒、出画或媒体稳定性。

在仓库根目录运行 `python3 -B scripts/macfield.py --symptom graphics` 查看排查入口。参阅 [案例](CASES.md)。
