"""Offline triage from the last visible boot stage and optional EFI review."""

_STEPS = {
    "firmware": (
        "核对电源、主板诊断灯、显示器输入和上次亮屏的接口。",
        "仍看不到固件画面时先排查硬件，暂停引导修改。",
        "对照原接线和输入源，先保留磁盘原状。",
        "现场确认能进入固件界面并看到目标物理盘。",
    ),
    "picker": (
        "记录固件启动项和物理盘，从已验证的独立救援盘只读核对 EFI 分区。",
        "启动项与分区无法唯一对应时暂停写入。",
        "仅在确认引导文件变动后考虑恢复原 EFI。",
        "从指定启动项确认 OpenCore 菜单和目标卷可见。",
    ),
    "volume": (
        "记录 OpenCore 菜单和选中项，从救援环境只读核对 APFS 容器、系统卷及已有引导日志。",
        "卷或容器缺失时暂停写入，保留原分区。",
        "保留现有卷，先核对上次可用的引导项。",
        "确认目标卷重新出现并能进入下一启动阶段。",
    ),
    "kernel": (
        "记录最后一条启动信息、崩溃报告首行和最近变动的扩展。高速 NVMe 新增 FeatureUnlock 后卡住时核对内核版本及加载顺序。",
        "重启循环或再次崩溃时停止尝试，保留原始日志。",
        "核实改动后按原版本成套恢复引导文件。",
        "从指定启动项观察是否越过原停顿点并进入登录界面。",
    ),
    "graphics": (
        "记录实屏信号、显卡接口和输入源。已有远程登录可用时只读核对图形进程，连接失败时另查网络和服务。",
        "黑屏、冻结或新增显卡重启报告时停止负载和切屏，保留保护文件。",
        "对照上次亮屏的接线和模式，核对两套图形插件是否冲突。",
        "分别记录进程状态、实屏登录界面和桌面交互。",
    ),
    "login": (
        "区分登录界面、认证后退回和桌面卡住，记录故障时间及对应会话日志。",
        "反复退回登录界面时停止重复尝试，保留账户和原始日志。",
        "先核对最近的登录项变更，保留原引导配置。",
        "现场确认登录后桌面可交互，并记录是否再次退回。",
    ),
    "unknown": (
        "补录最后可见画面、停留时间、冷启或唤醒及最近一次改动。",
        "阶段未明时暂停写入和反复重启。",
        "保留当前配置及上次可启动的备份。",
        "先确认最后可见阶段，再按对应步骤复查。",
    ),
}
STAGES = tuple(_STEPS)


def _evidence(audit):
    if audit is None:
        return ["未提供 EFI 审查结果。"]
    if type(audit) is not dict or type(audit.get("checks")) is not list or not audit["checks"]:
        return ["EFI 审查数据不完整，需重新核对副本。"]
    notes = ["仓库模板仅供对照。" if audit.get("source") == "repository-template"
             else "仅核对所选副本。"]
    if audit.get("targetBasis") == "examples":
        notes.append("按示例内核检查，需核对目标机实际版本。")
    if audit.get("payloads") is not True:
        notes.append("未检查引导文件和扩展实体。")
    if audit.get("bootLoaderChecked") is not True:
        notes.append("未检查备用启动入口。")
    codes = set()
    for row in audit["checks"]:
        if type(row) is not dict:
            return ["EFI 审查数据不完整，需重新核对副本。"]
        for key in ("issues", "review"):
            items = row.get(key)
            if type(items) is not list or any(type(item) is not str for item in items):
                return ["EFI 审查数据不完整，需重新核对副本。"]
            codes.update(items)
    if "template-identity" in codes:
        notes.append("平台身份含占位值，禁止直接部署。")
    if "graphics-conflict" in codes:
        notes.append("副本同时启用两套图形插件，需核对原配置。")
    if "missing-lilu" in codes or "lilu-order" in codes:
        notes.append("需核对扩展依赖及加载顺序。")
    if any(code.endswith("-missing") for code in codes):
        notes.append("副本缺少引导或配置引用的文件，需核对完整备份。")
    if any(code.endswith("-arch") for code in codes):
        notes.append("副本存在架构异常，需核对 Intel 64 位支持。")
    if codes:
        notes.append("审查有待核对项，暂停使用该副本恢复。")
    return notes


def decide(stage, audit=None):
    if type(stage) is not str or stage not in _STEPS:
        stage = "unknown"
    first, stop, rollback, verify = _STEPS[stage]
    evidence = ["实际启动来源未核实。", *_evidence(audit)]
    if stage in ("picker", "kernel"):
        rollback += ("先用独立救援盘核对物理盘与分区标识，另存故障版并核验已知可启动的完整备份。"
                     "目标或备份不明确时暂停写入。恢复后重新挂载读回并核对原启动项。")
    return dict(stage=stage, evidence=evidence, first=first, stop=stop, rollback=rollback, verify=verify)
