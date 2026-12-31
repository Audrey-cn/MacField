# 参与 MacField / Contributing

从[待验证项目](TODO.md)选一项，或直接[提交问题](https://github.com/Audrey-cn/MacField/issues/new/choose)。硬件兼容、驱动修复、排障步骤和反例都欢迎。涉及上游驱动时请附相应项目的 Issue 或 PR，便于跟进。

1. 写明机型系列、CPU/GPU、系统构建、接口、故障前后的变化和回退结果。标明实机、模拟环境或静态检查。
2. 一次变更一项。遇到黑屏、重置或无法恢复时停止。请勿为补齐样本重复触发崩溃。
3. 只提交最小脱敏片段。移除姓名、邮箱、账号、序列号、MLB、ROM、UUID、网络地址、密钥、私人路径和图片中的标识。不要上传原始报告、完整 EFI、固件转储或私人证书。
4. 保留上游来源和许可。请确认有权按目标文件的现有条款提交。兼容列表仅按本人同意的署名方式展示。

## 本地检查 / Local checks

```sh
python3 -B scripts/sanitize_config.py
python3 -B scripts/sanitize_config.py --hygiene
python3 -B -m unittest discover -s tests -p 'test_*.py'
```

Share a minimal redacted reproduction, including the OS build, device family, connector, one change, observed result and rollback. Separate hardware observations from offline checks. Keep personal identifiers, raw reports, firmware dumps, keys and complete EFI folders private. Retain upstream notices and link any related upstream contribution. Stop if the system resets or the display becomes unusable.

## 实机征集 / Hardware reports

找一个[对应的讨论](https://github.com/Audrey-cn/MacField#contribute)直接回复，或用[问题表单](https://github.com/Audrey-cn/MacField/issues/new/choose)提交新案例。不限机型，只有内屏或一块直连屏也能参加。标明版本、芯片、使用场景、观察时长、实际结果和未测项。成功、部分成功、失败都欢迎。只记录已有观察，保留停测保护。无需触发 GPU 重置、改引导或重复故障。

Reply in a [matching thread](https://github.com/Audrey-cn/MacField/blob/main/README.en.md#contribute) or use the [issue forms](https://github.com/Audrey-cn/MacField/issues/new/choose) for a new case. Any model is welcome, including laptops with only a built-in panel or setups with a single directly connected display. Include versions, chips, setup, duration, results and gaps. Successes, partial results and failures are welcome. Report existing observations only. Keep holds in place. No GPU reset, boot changes or fault reproduction are required.

## 贡献记录 / Contribution records

从 MacField 仓库首次公开起，以下任一贡献均符合条件。

- 本仓或相关上游项目合并的 PR。
- 经复现并被项目采纳的 Issue。
- 经维护者复核、填补验证空缺的独立实机测试。

请附相关链接。重复报告合并记录，同一结果只记一次。独立复测若补足机型、接线、系统版本或观察时长等空缺，可单独认定。维护者按证据复核，Star 和提交次数不计入资格。

Any one of these contributions qualifies from the day the MacField repository first became public.

- A merged PR here or in a relevant upstream project.
- An issue the project reproduces and accepts.
- Independent hardware testing that fills a coverage gap after maintainer review.

Link related work. Duplicate reports count once for the same result. An independent retest can qualify separately if it covers a missing model, connection, OS build or observation period. Maintainers review the evidence. Stars and commit counts do not qualify.

## 使用与授权 / Access and licensing

XeControl 2.52.1（139）及此前版本已有功能和对应修复持续免费开放，无需付款或激活。若未来推出新增独立高级模块，合格贡献者可凭贡献链接私下联系维护者，核验作者身份后领取该模块对应大版本的个人离线授权。授权非订阅，无需服务器，不绑定设备码。项目未承诺推出新模块或发布日期。请勿公开上传身份材料、授权信息或原始诊断资料。

All features available through XeControl 2.52.1 (139), including their maintenance fixes, remain free and unlocked. No payment or activation is required. If a new standalone premium module is released, qualifying contributors can privately send their contribution links to the maintainer for authorship verification and receive a personal offline license for that module's corresponding major version. There is no subscription, server requirement or device binding. No new module or date is promised. Keep identity documents, license details and raw diagnostics private.
