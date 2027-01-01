"""Validated settings and actions shared by the in-game controls."""
import json, os, threading, time
import ron_dg_bridge as bridge

status = {}
stop_event = threading.Event()

VALID_CHANNELS = ("A", "B", "AB")


def set_runtime(status_dict, stop_event_obj):
    """让 ron_dg_hub 注入共享的 status / stop_event（合并进程模式）"""
    global status, stop_event
    status = status_dict
    stop_event = stop_event_obj


def snapshot_status():
    snap = dict(status)
    st = snap.get("stats")
    if isinstance(st, dict):
        st = dict(st)
        if isinstance(st.get("events"), dict):
            st["events"] = dict(st["events"])
        if isinstance(st.get("energy"), dict):
            st["energy"] = {k: round(float(v), 2) for k, v in st["energy"].items()}
        snap["stats"] = st
    else:
        snap["stats"] = {}
    man = snap.get("manual")
    if isinstance(man, dict):
        snap["manual"] = dict(man)
    ev = snap.get("event")
    if isinstance(ev, dict):
        snap["event"] = dict(ev)
    evs = snap.get("events")
    if isinstance(evs, list):
        snap["events"] = [dict(x) if isinstance(x, dict) else x for x in evs]
    rx = snap.get("last_rx")
    if isinstance(rx, dict):
        snap["last_rx"] = dict(rx)
    return snap


EVENT_KINDS = bridge.EVENT_KINDS


def merge_events_patch(patch, cur_events):
    """校验并合并 events 局部更新；返回完整 events 结构，非法时抛 ValueError。"""
    if not isinstance(patch, dict):
        raise ValueError("events must be an object")
    cur = cur_events if isinstance(cur_events, dict) else {}
    out = {}
    for k in EVENT_KINDS:
        base = dict(bridge.DEFAULT_EVENTS[k])
        if isinstance(cur.get(k), dict):
            base.update(cur[k])
        if k in patch:
            p = patch[k]
            if not isinstance(p, dict):
                raise ValueError("events.%s must be an object" % k)
            if "enabled" in p:
                base["enabled"] = bool(p["enabled"])
            if "intensity" in p:
                try:
                    v = float(p["intensity"])
                except (TypeError, ValueError):
                    raise ValueError("events.%s.intensity must be a number" % k)
                base["intensity"] = round(max(0.0, min(100.0, v)), 1)
            if "duration" in p:
                try:
                    v = float(p["duration"])
                except (TypeError, ValueError):
                    raise ValueError("events.%s.duration must be a number" % k)
                base["duration"] = round(max(0.2, min(10.0, v)), 2)
            if k == "reload" and "threshold" in p:
                try:
                    v = int(round(float(p["threshold"])))
                except (TypeError, ValueError):
                    raise ValueError("events.reload.threshold must be a number")
                base["threshold"] = max(0, min(60, v))
            if "wave" in p:
                w = bridge.safe_wave_name(p["wave"])
                if not w or not bridge.load_wave(w):
                    raise ValueError("wave not found: " + str(p["wave"]))
                base["wave"] = w
        out[k] = base
    return out


def dispatch(path, data, respond):
    """Validate and execute a game UI command."""
    try:
        if path == "config":
            if "estop" in data:
                raise ValueError("Use the estop command")
            allowed = ("max_intensity", "gain_per_hp", "hit_pulse", "decay_per_sec",
                       "wave_name", "wave_ticks",
                       "ws_url", "channel", "pulse_duration_sec",
                       "friendly_fire", "hud_visible", "hud_scale", "hud_pos", "hud_opacity",
                       "hud_anchor", "hud_dx", "hud_dy",
                       "ui_lang", "ui_theme", "hotkeys", "events")
            patch = {k: data[k] for k in allowed if k in data}
            if "events" in patch:
                cur_cfg = bridge.load_config()
                patch["events"] = merge_events_patch(data["events"], cur_cfg.get("events"))
            if "hotkeys" in patch:
                hk_in = patch["hotkeys"]
                if not isinstance(hk_in, dict):
                    raise ValueError("hotkeys must be an object")
                cur_hk = bridge.load_config().get("hotkeys") or {}
                merged_hk = bridge.normalize_hotkeys(cur_hk)
                for action, key_name in hk_in.items():
                    if action not in bridge.HOTKEY_ACTIONS:
                        raise ValueError("unknown hotkey action: %s" % action)
                    if isinstance(key_name, str):
                        key_name = key_name.strip().upper()
                    if key_name not in bridge.VALID_KEY_SET:
                        raise ValueError("不支持的按键: %s" % (key_name,))
                    merged_hk[action] = key_name
                if len(set(merged_hk.values())) != len(merged_hk):
                    raise ValueError("按键重复：同一按键不能绑定多个功能")
                patch["hotkeys"] = merged_hk
            if "max_intensity" in patch:
                patch["max_intensity"] = max(0, min(100, float(patch["max_intensity"])))
            if "gain_per_hp" in patch:
                patch["gain_per_hp"] = max(0, min(5, float(patch["gain_per_hp"])))
            if "hit_pulse" in patch:
                patch["hit_pulse"] = max(0, min(30, float(patch["hit_pulse"])))
            if "decay_per_sec" in patch:
                patch["decay_per_sec"] = max(0, min(50, float(patch["decay_per_sec"])))
            if "hud_scale" in patch:
                patch["hud_scale"] = max(0.6, min(2.5, float(patch["hud_scale"])))
            if "hud_opacity" in patch:
                patch["hud_opacity"] = max(0.3, min(1.0, float(patch["hud_opacity"])))
            if "hud_pos" in patch:
                if patch["hud_pos"] not in ("tr", "tl", "br", "bl"):
                    raise ValueError("hud_pos must be tr/tl/br/bl")
                if "hud_anchor" not in patch:
                    patch["hud_anchor"] = patch["hud_pos"]
            if "hud_anchor" in patch:
                if patch["hud_anchor"] not in bridge.ANCHORS:
                    raise ValueError("hud_anchor must be one of " + "/".join(bridge.ANCHORS))
            if "hud_dx" in patch:
                patch["hud_dx"] = max(-2000, min(2000, int(round(float(patch["hud_dx"])))))
            if "hud_dy" in patch:
                patch["hud_dy"] = max(-2000, min(2000, int(round(float(patch["hud_dy"])))))
            if "ui_theme" in patch and patch["ui_theme"] not in ("light", "dark"):
                raise ValueError("Invalid theme")
            if "ui_lang" in patch:
                lng = str(patch["ui_lang"]).strip().lower()
                if lng not in ("zh", "en"):
                    raise ValueError("ui_lang must be zh or en")
                patch["ui_lang"] = lng
            if "channel" in patch:
                ch = str(patch["channel"]).upper()
                if ch not in VALID_CHANNELS:
                    raise ValueError("channel must be A/B/AB")
                patch["channel"] = ch
            if "wave_ticks" in patch:
                patch["wave_ticks"] = max(-1, min(10000, int(patch["wave_ticks"])))
            if "friendly_fire" in patch:
                patch["friendly_fire"] = patch["friendly_fire"] is True
            if "hud_visible" in patch:
                patch["hud_visible"] = bool(patch["hud_visible"])
            if "ws_url" in patch:
                u = str(patch["ws_url"]).strip()
                if not u.startswith(("ws://", "wss://")):
                    raise ValueError("ws_url must start with ws:// or wss://")
                patch["ws_url"] = u
            if "wave_name" in patch and not bridge.load_wave(patch["wave_name"]):
                raise ValueError("wave not found: " + str(patch["wave_name"]))
            cfg = bridge.save_config(patch)
            return respond(200, {"ok": True, "config": cfg})
        elif path == "import":
            if isinstance(data.get("wave"), dict):
                wave = data["wave"]
            elif isinstance(data.get("content"), str):
                wave = json.loads(data["content"])
            else:
                wave = {k: v for k, v in data.items() if k != "apply"}
            norm = bridge.validate_wave(wave)
            path_out = bridge.wave_path(norm["name"])
            if not path_out:
                raise ValueError("invalid wave name")
            tmp = path_out + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(norm, f, ensure_ascii=False, indent=2)
                f.write("\n")
            os.replace(tmp, path_out)
            if data.get("apply", True):
                bridge.save_config({"wave_name": norm["name"],
                                    "wave_ticks": norm.get("ticks", -1)})
            return respond(200, {"ok": True, "wave": norm})
        elif path == "regen":
            status["force_reconnect"] = True
            return respond(200, {"ok": True})
        elif path == "estop":
            on = data.get("estop")
            if not isinstance(on, bool):
                raise ValueError("estop must be true or false")
            if on:
                # 停止不依赖磁盘；仅桥接线程确认实际状态。
                status.update(stop_requested=True, resume_requested=False, manual=None)
            elif not status.get("paired") or status.get("stop_requested"):
                raise ValueError("Pair first and wait for stop")
            bridge.save_config({"estop": on})
            if not on:
                status["resume_requested"] = True
            return respond(200, {"ok": True, "estop": on})
        elif path == "manual":
            if not status.get("paired"):
                raise ValueError("Pair first")
            if status.get("estop", True) or status.get("stop_requested"):
                raise ValueError("Output off")
            cfg = bridge.load_config()
            max_i = max(0.0, min(100.0, float(cfg.get("max_intensity", 0) or 0)))
            try:
                val = float(data.get("value", 0))
            except (TypeError, ValueError):
                raise ValueError("value must be a number")
            try:
                hold = float(data.get("hold", 1.5))
            except (TypeError, ValueError):
                hold = 1.5
            val = max(0.0, min(max_i, val))
            hold = max(0.2, min(10.0, hold))
            status["manual"] = {"value": val, "until": time.time() + hold}
            return respond(200, {"ok": True, "value": val, "hold": hold, "max": max_i})
        elif path == "stats/reset":
            # 桥接器下一轮以 Lua 当前累计值为新基线后清零（旗标方式避免被轮询覆盖）
            status["stats_reset"] = True
            st = status.get("stats")
            if isinstance(st, dict):
                st["hits"] = 0
                st["total_damage"] = 0.0
                st["friendly_damage"] = 0.0
                st["peak"] = 0.0
                st["started"] = time.time()
                st["events"] = {k: 0 for k in EVENT_KINDS}
                st["energy"] = {k: 0.0 for k in bridge.ENERGY_KINDS}
            bridge.reset_history(time.time())
            return respond(200, {"ok": True})
        elif path == "quit":
            stop_event.set()
            return respond(200, {"ok": True})
        else:
            return respond(404, {"ok": False, "error": "not found"})
    except Exception as exc:
        return respond(400, {"ok": False, "error": str(exc)})
