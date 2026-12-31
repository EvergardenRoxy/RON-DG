"""Format live telemetry for the native HUD."""
def clamp(v, lo, hi):
    return lo if v < lo else hi if v > hi else v

_KEY_LABELS = {
    "ZERO": "0", "ONE": "1", "TWO": "2", "THREE": "3", "FOUR": "4",
    "FIVE": "5", "SIX": "6", "SEVEN": "7", "EIGHT": "8", "NINE": "9",
    "SPACE": "Space", "RETURN": "Enter", "TAB": "Tab", "ESCAPE": "Esc",
    "BACKSPACE": "Backspace", "DEL": "Delete", "INS": "Insert",
    "PAGE_UP": "PgUp", "PAGE_DOWN": "PgDn", "CAPS_LOCK": "CapsLock",
    "NUM_LOCK": "NumLock", "SCROLL_LOCK": "ScrLock", "PAUSE": "Pause",
    "PRINT_SCREEN": "PrtSc", "APPS": "Menu",
    "LEFT_ARROW": "←", "UP_ARROW": "↑", "RIGHT_ARROW": "→", "DOWN_ARROW": "↓",
    "MULTIPLY": "Num*", "ADD": "Num+", "SEPARATOR": "Num,", "SUBTRACT": "Num-",
    "DECIMAL": "Num.", "DIVIDE": "Num/",
    "OEM_MINUS": "-", "OEM_PLUS": "=", "OEM_COMMA": ",", "OEM_PERIOD": ".",
    "OEM_TWO": "/", "OEM_THREE": "`", "OEM_ONE": ";", "OEM_SEVEN": "'",
    "OEM_FOUR": "[", "OEM_FIVE": "\\", "OEM_SIX": "]", "OEM_EIGHT": "?",
    "OEM_102": "<",
}
for _d in ("ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE"):
    _KEY_LABELS["NUM_" + _d] = "Num" + _KEY_LABELS[_d]


def key_label(name):
    name = str(name or "")
    return _KEY_LABELS.get(name, name)



# 中英文切换（cfg.ui_lang == "en" 时 HUD 全部英文；游戏内控制台共用同一配置）
_LABELS_EN = {
    "输出锁定": "Locked", "等待游戏": "Wait Game", "桥接离线": "No Bridge",
    "等待通道上限": "Wait limits", "正在停止": "Stopping",
    "中继断开": "Relay Down", "等待扫码": "Scan QR", "测试输出": "Test Output",
    "已连接": "Connected",
    "受击": "Hit", "闪光弹": "Flash", "催泪瓦斯": "Gas", "换弹癌": "Reload",
    "击杀平民": "Civilian kill",
    "输出已关闭": "Output off", "未配对": "Not paired", "事件": "Event",
}
_WAVE_EN = {"冲击": "Impact", "呼吸": "Breath", "渐强": "Crescendo", "经典": "Classic", "脉冲": "Pulse"}


def _lbl(text, en):
    s = str(text)
    return _LABELS_EN.get(s, s) if en else s


def _wave_label(name, en):
    s = str(name)
    return _WAVE_EN.get(s, s) if en else s


def resolve_hotkeys(cfg):
    hk = (cfg or {}).get("hotkeys")
    hk = hk if isinstance(hk, dict) else {}
    out = {}
    for k, default in (("open_menu", "F5"), ("toggle_hud", "F6"), ("estop", "F9"),
                       ("resume", "F10"), ("wave_next", "F7"), ("wave_prev", "F8")):
        v = hk.get(k)
        out[k] = v if isinstance(v, str) and v else default
    return out


def build_view(state, state_fresh, net_ok, status, cfg, flash_until, flash_dmg, now):
    """返回要绘制的展示数据"""
    status = status or {}
    state = state or {}
    cfg = cfg or {}
    en = str(cfg.get("ui_lang") or "zh").lower().startswith("en")
    estop = status.get("estop", True)
    max_int = float(cfg["max_intensity"])
    connected = bool(status.get("connected"))
    paired = bool(status.get("paired"))
    reporting = net_ok and connected and paired
    # 主数值为桥接器目标百分比，不代表硬件实际输出。
    value = float(status.get("intensity", 0)) if reporting else 0.0
    manual_active = bool(status.get("manual_active")) and net_ok
    ev = status.get("event")
    ev_active = reporting and not estop and bool(ev)
    ev_label = ev["label"] if ev_active else ""
    status_ok = False
    channels = cfg["channel"].lower()
    if not net_ok:
        status_text = _lbl("桥接离线", en)
    elif not connected:
        status_text = _lbl("中继断开", en)
    elif not paired:
        status_text = _lbl("等待扫码", en)
    elif status.get("stop_requested"):
        status_text = _lbl("正在停止", en)
    elif any(not 0 < (status.get("limit_" + ch) or 0) <= 200 for ch in channels):
        status_text = _lbl("等待通道上限", en)
    elif status.get('death_fade') and not estop:
        status_text = 'Death fade' if en else '死亡衰减'
    elif not state_fresh or not state.get("hp"):
        status_text = _lbl("等待游戏", en)
    elif estop:
        status_text = _lbl("输出锁定", en)
    elif manual_active:
        status_text = _lbl("测试输出", en)
    elif ev_active:
        status_text = _lbl(ev_label, en)
    else:
        status_text = _lbl("已连接", en)
        status_ok = True

    hit = (now < flash_until or ev_active) and not estop

    hp = state.get("hp") if state_fresh else None
    hp_max = state.get("max") if state_fresh else None
    hp_word = "HP" if en else "血量"
    if hp is None:
        hp_text = hp_word + " --"
    else:
        try:
            if hp_max is None:
                hp_text = "%s %d" % (hp_word, int(round(float(hp))))
            else:
                hp_text = "%s %d/%d" % (hp_word, int(round(float(hp))), int(round(float(hp_max))))
        except (TypeError, ValueError):
            hp_text = hp_word + " --"

    wave = (ev.get("wave") if ev_active else None) or status.get("wave") or cfg["wave_name"]
    wave_text = ("Wave " if en else "波形 ") + _wave_label(wave, en)

    # 最近一次从游戏收到的事件：受击 / 闪光弹 / 催泪瓦斯 / 换弹癌
    rx = status.get("last_rx")
    rx_text = ("Rx --" if en else "收到 --")
    if isinstance(rx, dict) and rx.get("label"):
        try:
            age = now - float(rx.get("ts") or 0)
        except (TypeError, ValueError):
            age = 999.0
        if 0 <= age <= 8.0:
            detail = str(rx.get("detail") or "").strip()
            if en and detail:
                for _zh, _en in _WAVE_EN.items():
                    detail = detail.replace(_zh, _en)
            note = _lbl(str(rx.get("note") or "").strip(), en)
            parts = [_lbl(str(rx.get("label")), en)]
            if detail:
                parts.append(detail)
            if note:
                parts.append("· " + note)
            rx_text = ("Rx " if en else "收到 ") + " ".join(parts)

    hk = resolve_hotkeys(cfg)
    if estop:
        hint_text = key_label(hk["resume"]) + (" Resume" if en else " 恢复")
    else:
        hint_text = key_label(hk["estop"]) + (" Off" if en else " 关闭")

    # APP 回传的是原始通道值，不能用目标百分比填补缺失回报。
    readings = []
    for ch in channels:
        raw = status.get("device_" + ch) if reporting else None
        readings.append(ch.upper() + ":" + (str(raw) if raw is not None else "--"))
    out_text = "APP " + " ".join(readings)

    hit_word = "Hit" if en else "受击"
    limit_word = "Limit" if en else "上限"
    right_top = ("%s -%.1f" % (hit_word, flash_dmg)) if hit else ("%s %d%%" % (limit_word, int(round(max_int))))
    if ev_active and now >= flash_until:
        right_top = _lbl(ev_label, en)
    elif ev_active:
        right_top = "%s -%.1f" % (_lbl(ev_label, en), flash_dmg)
    return dict(percent_text='%.1f%%' % value if reporting else '--', fraction=clamp(value/max_int,0,1) if max_int else 0,
                estop=estop, hit=hit, status_text=status_text, ok=status_ok,
                right_top=right_top, hp_text=hp_text, wave_text=wave_text,
                hint_text=hint_text, rx_text=rx_text, out_text=out_text)
