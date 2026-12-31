# 参与 MacField / Contributing

从[待验证项目](TODO.md)选一项，或直接[提交问题](https://github.com/Audrey-cn/MacField/issues/new/choose)。硬件兼容、驱动修复、排障步骤和反例都欢迎。涉及上游驱动时请附相应项目的 Issue 或 PR，便于跟进。

1. 写明机型系列、CPU/GPU、系统构建、接口、故障前后的变化和回退结果。标明实机、模拟环境或静态检查。
2. 一次变更一项。遇到黑屏、重置或无法恢复时停止。请勿为补齐样本重复触发崩溃。
3. 只提交最小脱敏片段。移除姓名、邮箱、账号、序列号、MLB、ROM、UUID、网络地址、密钥、私人路径和图片中的标识。不要上传原始报告、完整 EFI、固件转储或私人证书。
4. 保留上游来源和许可。请确认有权按目标文件的现有条款提交。公开署名使用 GitHub 用户名，额外展示需本人同意。

## 本地检查 / Local checks

```sh
python3 -B scripts/sanitize_config.py
python3 -B scripts/sanitize_config.py --hygiene
python3 -B -m unittest discover -s tests -p 'test_*.py'
```

Share a minimal redacted reproduction, including the OS build, device family, connector, one change, observed result and rollback. Separate hardware observations from offline checks. Keep personal identifiers, raw reports, firmware dumps, keys and complete EFI folders private. Retain upstream notices and link any related upstream contribution. Stop if the system resets or the display becomes unusable.

## 贡献与使用 / Access

当前公开功能免费使用，无需激活。有效的复现、修复和上游贡献都可以记入项目记录。未来贡献者权益仍在讨论，本次没有付费功能、激活码或奖励承诺。

Current public features are free to use. No activation or payment is required. Contributor benefits are under discussion. No license rewards are promised in this release.
