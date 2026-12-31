"""Compare two filtered MacField snapshots without inferring a wake cycle."""


def _counts(report, section, fields):
    values = report.get(section, {})
    return {key: values[key] for key in fields
            if type(values.get(key)) is int and values[key] >= 0}


def _wake(current, baseline, evidence):
    fields = ('sleep', 'wake', 'darkWake')
    labels = ('睡眠', '用户唤醒', '后台唤醒')
    now = _counts(current, 'sleep', fields)
    before = _counts(baseline, 'sleep', fields)
    for title, counts in (('对照', before), ('当前', now)):
        if counts:
            evidence.append(title + '计数 ' + '，'.join(
                f'{label} {counts.get(key, "缺失")}' for key, label in zip(fields, labels)))
    delta = {key: now[key] - before[key] for key in fields if key in now and key in before}
    if any(value < 0 for value in delta.values()):
        evidence.append('计数回退，可能重启或重置。先核对启动时间，暂停跨报告配对。')
        return 'unknown'
    if len(delta) != len(fields):
        evidence.append('前后睡醒计数不足，需补齐同次启动的对照。')
        return 'unknown'
    if delta['sleep'] and delta['wake']:
        evidence.append('睡眠和用户唤醒均增加，列为整机唤醒候选。需核对同次启动及日志配对。')
        return 'candidate'
    if delta['darkWake'] and not delta['wake']:
        evidence.append('后台唤醒计数增加，用户唤醒未增加。')
    elif delta['sleep'] or delta['wake']:
        evidence.append('睡眠与用户唤醒未同时增加，缺少配对证据。')
    else:
        evidence.append('睡醒计数无增量。')
    return 'unknown'


def _kernel(current, start, status, evidence):
    if start is None:
        return "unknown", status
    events = _counts(current, "kernelEvents", ("sleep", "wake"))
    if not events:
        return "unknown", status
    if events.get("sleep", -1) <= start:
        if "sleep" not in events:
            return "unknown", status
        evidence.append("内核最后一次睡眠早于对照或在边界上。可能仅息屏，不能记为整机睡醒或恢复失败。")
        return "no-new-sleep", "unknown"
    if events.get("wake", -1) <= events["sleep"]:
        evidence.append("有新的睡眠记录，尚缺时间更晚的内核唤醒记录。")
        return "incomplete", "unknown"
    if status != "candidate":
        evidence.append("新内核睡醒记录尚缺对应的用户睡醒计数，需核对后台唤醒与采样时机。")
        return "unconfirmed", status
    evidence.append("最新内核睡眠、唤醒均在窗口内，间隔约 %d 秒。实屏和交互需另行确认。" %
                    (events["wake"] - events["sleep"]))
    return "paired", "observed"


def decide(current, baseline=None, *, case=None, protected=False, start=None):
    baseline = baseline or {}
    evidence = []
    status = _wake(current, baseline, evidence)
    kernel, status = _kernel(current, start, status, evidence)
    usb = {'usbDevices': 'USB 设备', 'usbHIDInterfaces': 'USB HID 接口',
           'usbControllers': 'USB 控制器'}
    before = _counts(baseline, 'usb', usb)
    now = _counts(current, 'usb', usb)
    for key, label in usb.items():
        if key in before and key in now and before[key] != now[key]:
            evidence.append(f'{label}数量 {before[key]} → {now[key]}，核对接线和重新枚举。')
            status = 'attention'

    for section, key, label, states in (
        ('audio', 'defaultOutput', '默认音频输出',
         {'ready': '就绪', 'none': '无输出', 'offline': '离线', 'noStream': '无音频流'}),
        ('radio', 'awdl', 'AWDL', {'running': '就绪', 'down': '未运行', 'up': '已启用但未运行', 'absent': '未枚举'}),
    ):
        previous = states.get(baseline.get(section, {}).get(key))
        value = states.get(current.get(section, {}).get(key))
        if value:
            evidence.append(f'{label} {previous} → {value}' if previous else f'{label} {value}')
            if value != '就绪' and (section == 'audio' or previous == '就绪'):
                status = 'attention'
    old = baseline.get('audio', {}).get('outputTransport')
    new = current.get('audio', {}).get('outputTransport')
    if old and new and old != new and 'unknown' not in (old, new):
        evidence.append('音频输出连接方式变化，核对默认输出选择。')
        status = 'attention'

    first = '先核对启动时间和 pmset -g log，记录首键响应、亮屏时间和接线。'
    if case == 'sv9':
        first += 'SV9 熄屏后可继续运行数十秒。等风扇停转并核对系统记录。若有黑边，先拍照保留原显示档，再检查唤醒黑边修复。'
    return dict(
        status=status, kernel=kernel, evidence=evidence,
        first=first,
        stop=('保持投屏停测。' if protected else '') + '黑屏、失去响应或新增 GPU 重启报告时停止复测，保留现场记录。',
        rollback='保留睡前配置。若已手动改动接线、显示档或音频输出，待系统稳定后逐项恢复原值。',
        verify='先确认同一台机器，按时间配对睡眠和完整唤醒，现场核对屏幕边缘、键鼠、音频、联网和读盘。设备数量变化单独无法判定故障。',
    )
