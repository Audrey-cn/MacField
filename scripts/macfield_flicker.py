"""Offline display checks for reports without timestamped display events."""


def mode(raw):
    if not isinstance(raw, dict):
        return {}
    keys = ("width", "height", "pixelWidth", "pixelHeight")
    if any(type(raw.get(k)) is not int or not 1 <= raw[k] <= 16384 for k in keys):
        return {}
    result = {k: raw[k] for k in keys}
    if type(raw.get("milliHz")) is int and 1000 <= raw["milliHz"] <= 1000000:
        result["milliHz"] = raw["milliHz"]
    return result


def _label(p):
    rate = f'{p["milliHz"]/1000:g} Hz' if "milliHz" in p else "刷新率未知"
    return f'{p["width"]}×{p["height"]} 桌面，{p["pixelWidth"]}×{p["pixelHeight"]} 渲染，{rate}'


def decide(current=None, earlier=None, *, protected=False):
    now, old = mode(current), mode(earlier)
    evidence = []
    if old:
        evidence.append("此前内屏 " + _label(old))
    if now:
        evidence.append("当前内屏 " + _label(now))
    if now and old and "milliHz" in now and now.get("milliHz") == old.get("milliHz"):
        same_pixels = all(old[k] == now[k] for k in ("pixelWidth", "pixelHeight"))
        same_size = all(old[k] == now[k] for k in ("width", "height"))
        if same_pixels and not same_size:
            evidence.append("渲染尺寸、刷新率相同，桌面尺寸不同。核对应用缩放和窗口合成。")
        if same_size and not same_pixels:
            evidence.append("桌面尺寸、刷新率相同，渲染尺寸变化。核对 HiDPI 开关前后的现场表现。")
    evidence.append("报告缺少闪屏时刻和对应的显示日志，原因待查。")
    return dict(
        id='flicker', status='unknown',
        evidence=evidence,
        first='先记录原显示档。退出 XeControl 后观察系统设置和菜单栏是否仍闪。'
              '若两档可用且画面稳定，手动对比同一屏幕、同一输出分辨率和刷新率下的 1x 与 2x 缩放。',
        stop=('保持投屏停测。' if protected else '') + '黑屏、失去响应或新增 GPU 重启报告时停止复测，保留现场记录。',
        rollback='画面稳定后手动恢复原缩放档，按需重新打开 XeControl。',
        verify='每档分别记录唤醒后和稳态的观察时段、闪屏时刻及位置。'
               '仅记录对应时段实际出现的 Pipe Underrun occurred 或 VBlank Timeout 及其时间。'
               '核对事件与闪屏是否同时出现。hwEnable/Disable 和网络扫描失败不作为闪屏证据。',
    )
