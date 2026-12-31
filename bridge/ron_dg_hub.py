#!/usr/bin/env python3
"""RON-DG native game hub."""
import argparse
import ctypes
import os
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

TEMP_DIR = os.environ.get("TEMP") or os.environ.get("TMP") or "."
LOG_PATH = os.path.join(TEMP_DIR, "RON-DG_hub.log")
PID_PATH = os.path.join(TEMP_DIR, "RON-DG_hub.pid")
HEARTBEAT_PATH = os.path.join(TEMP_DIR, "RON-DG_hub.hb")

# 由 start_auto.bat 用 pythonw 启动时没有控制台：stdout/stderr 为 None，print 会报错。
# 统一重定向到临时日志文件，保证后台无窗口运行稳定。
if sys.stdout is None or sys.stderr is None:
    try:
        _out = open(os.path.join(TEMP_DIR, "RON-DG_hub_console.log"),
                    "a", encoding="utf-8", buffering=1)
    except OSError:
        _out = open(os.devnull, "w")
    if sys.stdout is None:
        sys.stdout = _out
    if sys.stderr is None:
        sys.stderr = _out

import ron_dg_bridge as bridge        # noqa: E402
import controls

GAME_PROC_PREFIXES = ("readyornot", "ready or not")


def _log(msg):
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write("[%s] %s\n" % (time.strftime("%H:%M:%S"), msg))
    except OSError:
        pass


def _single_instance(name="RON-DGHub"):
    """同名的 hub 只允许一个实例（返回 mutex 句柄防止被 GC 释放）"""
    if sys.platform != "win32" or os.environ.get("COYOTE_HUB_ALLOW_MULTI") == "1":
        return True
    try:
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        h = k32.CreateMutexW(None, False, "Local\\" + name)
        if ctypes.get_last_error() == 183:  # ERROR_ALREADY_EXISTS
            return None
        return h
    except Exception:
        return True


def game_process_running():
    """当前是否有《严阵以待》游戏进程（ReadyOrNot-Win64-Shipping.exe 等）。"""
    if sys.platform != "win32":
        return False
    try:
        import ctypes.wintypes as wt
        TH32CS_SNAPPROCESS = 0x00000002
        INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value

        class PROCESSENTRY32W(ctypes.Structure):
            _fields_ = [
                ("dwSize", wt.DWORD),
                ("cntUsage", wt.DWORD),
                ("th32ProcessID", wt.DWORD),
                ("th32DefaultHeapID", ctypes.c_void_p),
                ("th32ModuleID", wt.DWORD),
                ("cntThreads", wt.DWORD),
                ("th32ParentProcessID", wt.DWORD),
                ("pcPriClassBase", ctypes.c_long),
                ("dwFlags", wt.DWORD),
                ("szExeFile", wt.WCHAR * 260),
            ]

        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.CreateToolhelp32Snapshot.argtypes = [wt.DWORD, wt.DWORD]
        k32.CreateToolhelp32Snapshot.restype = wt.HANDLE
        k32.Process32FirstW.argtypes = [wt.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
        k32.Process32FirstW.restype = wt.BOOL
        k32.Process32NextW.argtypes = [wt.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
        k32.Process32NextW.restype = wt.BOOL
        k32.CloseHandle.argtypes = [wt.HANDLE]

        snap = k32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
        if not snap or snap == INVALID_HANDLE_VALUE or snap == -1:
            return False
        try:
            entry = PROCESSENTRY32W()
            entry.dwSize = ctypes.sizeof(PROCESSENTRY32W)
            ok = k32.Process32FirstW(snap, ctypes.byref(entry))
            while ok:
                name = (entry.szExeFile or "").strip().lower()
                if any(name.startswith(p) for p in GAME_PROC_PREFIXES):
                    return True
                ok = k32.Process32NextW(snap, ctypes.byref(entry))
        finally:
            k32.CloseHandle(snap)
    except Exception:
        return False
    return False


def _write_heartbeat():
    try:
        with open(HEARTBEAT_PATH + ".tmp", "w", encoding="ascii") as f:
            f.write("%d\n" % int(time.time()))
        os.replace(HEARTBEAT_PATH + ".tmp", HEARTBEAT_PATH)
    except OSError:
        pass


def _state_path():
    p = os.environ.get("COYOTE_STATE_FILE")
    if p:
        return os.path.expandvars(os.path.expanduser(p))
    try:
        return bridge.load_config().get("state_file") or os.path.join(TEMP_DIR, "RON-DG_state.json")
    except Exception:
        return os.path.join(TEMP_DIR, "RON-DG_state.json")


def main():
    ap = argparse.ArgumentParser(description="RON-DG: device bridge + in-game UMG")
    ap.add_argument("--quiet", action="store_true", help="不打印桥接器逐条日志")
    ap.add_argument("--watch-game", action="store_true",
                    help="监控游戏进程，游戏退出后自动退出（start_auto.bat 使用）")
    args = ap.parse_args()
    mutex = _single_instance()
    if mutex is None:
        print("RON-DG hub is already running (another window). Exiting.", flush=True)
        return 0

    status = {"estop": True}
    stop_event = threading.Event()
    controls.set_runtime(status, stop_event)

    from game_ui import GameUI
    game_ui = GameUI(TEMP_DIR, status, stop_event, _log)
    ctx = {"bridge_thread": None, "stopping": False}
    stop_done = threading.Event()

    def stop_all(reason="exit"):
        if ctx["stopping"]:
            stop_done.wait(3.5)
            return
        ctx["stopping"] = True
        _log("stopping hub: " + reason)
        stop_event.set()
        bt = ctx["bridge_thread"]
        if bt is not None and bt.is_alive():
            bt.join(timeout=1.5)          # 桥接线程退出前会发 strength 0 + clear 两通道
        game_ui.close()
        for p in (PID_PATH, HEARTBEAT_PATH):
            try:
                os.remove(p)
            except OSError:
                pass
        _log("hub stopped (%s)" % reason)
        stop_done.set()

    def install_console_handler():
        """关闭控制台窗口 / 注销 / 关机时做安全收尾再退出，避免残留 HUD 或设备继续输出。"""
        if sys.platform != "win32":
            return None
        try:
            handler_t = ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_uint)

            def _on_ctrl(ctrl_type):
                # 0=Ctrl+C、1=Ctrl+Break 交回 Python（KeyboardInterrupt -> finally -> stop_all）
                # 2=关闭窗口、5=注销、6=关机 时 Windows 会直接终止进程，先抢时间收尾
                if ctrl_type in (2, 5, 6):
                    threading.Thread(
                        target=lambda: (stop_all("console closed"), os._exit(0)),
                        daemon=True).start()
                    stop_done.wait(3.5)
                    return True
                return False

            cb = handler_t(_on_ctrl)
            ctypes.windll.kernel32.SetConsoleCtrlHandler(cb, True)
            return cb  # 保留引用，防止回调对象被回收
        except Exception:
            return None

    # ---- 1) 桥接器 ----
    bridge_thread = threading.Thread(
        target=bridge.run_bridge, args=(status, stop_event),
        kwargs={"verbose": not args.quiet}, name="bridge", daemon=True)
    ctx["bridge_thread"] = bridge_thread
    bridge_thread.start()

    try:
        with open(PID_PATH, "w", encoding="ascii") as f:
            f.write(str(os.getpid()))
    except OSError:
        pass
    _write_heartbeat()
    ctrl_ref = install_console_handler()
    _log("native hub started")
    state_path = _state_path()

    last_hb = 0.0
    # 游戏进程监控：--watch-game 必定开启；手动启动时若游戏正在运行也顺带开启
    watch_game = bool(args.watch_game)
    saw_game = False
    if not watch_game and game_process_running():
        watch_game = True
        saw_game = True
    missing_since = None
    started_at = time.time()
    last_proc_check = 0.0
    stop_reason = "exit"

    try:
        while True:
            time.sleep(0.04 if game_ui.view not in ('', 'closed') else 0.10)
            if stop_event.is_set():          # 收到退出请求
                print("\n[RON-DG] quit requested...", flush=True)
                break
            if not bridge_thread.is_alive():
                stop_reason = "bridge thread exited unexpectedly; check device output"
                print("[RON-DG] " + stop_reason, file=sys.stderr, flush=True)
                return 1  # finally 记录原因并撤销 Hub 心跳
            now = time.time()
            if now - last_hb >= 1.0:
                last_hb = now
                _write_heartbeat()
            st = bridge.read_state(state_path)
            game_ui.poll(st, now)

            # 游戏退出自动退出 hub：--watch-game 启动、或运行期间检测到游戏进程都会开启监控
            if now - last_proc_check >= 1.5:
                last_proc_check = now
                running = game_process_running()
                if running:
                    if not watch_game:
                        watch_game = True
                        _log("game process detected -> auto-exit watch enabled")
                    saw_game = True
                    missing_since = None
                    stop_reason = "exit"
                elif watch_game and saw_game:
                    if missing_since is None:
                        missing_since = now
                        _log("game process not found -> hub will exit soon")
                    elif now - missing_since >= 4.0:
                        stop_reason = "game exited"
                        print("\n[RON-DG] game exited -> stopping hub...", flush=True)
                        break
                elif watch_game and now - started_at > 90.0:
                    # 一直没检测到游戏进程（进程名不符等）：关闭监控，避免误退出
                    watch_game = False
                    _log("watch-game disabled: game process never detected")
    except KeyboardInterrupt:
        print("\n[RON-DG] stopping hub...", flush=True)
    finally:
        stop_all(stop_reason)
        print("[RON-DG] hub stopped, all background threads closed.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
