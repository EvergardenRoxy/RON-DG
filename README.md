# RON-DG · v27.3.1

[中文](#zh) · [English](#en) · [GPL-3.0-only](LICENSE)

<a id="zh"></a>
## 中文

**v27.3.1 测试候选版**：修复滑块范围变化时的数值漂移，游戏报告暂停时收起面板并释放按住测试，减少文件短暂占用导致的读取失败。联机时 ESC 不一定暂停游戏，可用 F5 关闭面板。两次原生闪退尚未确认解决；如再发生，请在重启前保存当次 UE4SS 日志，记录玩家角色、操作和已加载的 Mod。

RON-DG 是非官方的《Ready or Not》与 DG-LAB 郊狼联动模组。游戏内菜单和 HUD 展示角色状态、联动事件和设备回报；独立的 Python 后台通过 DG-LAB App 控制设备。

> **关闭菜单不会暂停游戏或停止输出。** F9 是软件停止请求，断网、游戏卡死或进程退出时不能保证送达。遵循设备说明，先在 App 内设置各通道上限，确保随时能直接停止设备。界面百分比不是实测电流，默认配置也不是安全保证。

### 安装与首次连接

1. 准备 Windows 版游戏、与当前游戏版本兼容的 [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) 和 Python 3（建议 3.10 或更新版本，标准库即可）。确保 `python --version` 可用。仓库不含游戏、UE4SS、Python 或 DG-LAB App。
2. 退出游戏和旧 Hub。升级前备份 `bridge/config.json` 和 `bridge/waves/`。将仓库内容放入当前 UE4SS 的 `Mods/RON-DG/`，确认 `enabled.txt` 和 `Scripts/main.lua` 在下面所示位置，不要多嵌套一层目录。

   ```text
   Mods/RON-DG/
   ├── enabled.txt
   ├── start_auto.bat
   ├── Scripts/main.lua
   └── bridge/ron_dg_hub.py
   ```

3. 启动游戏，进入可操作场景。默认自动启动 Hub。先在不连接设备时按 F5，检查菜单、血量和按键。
4. 在 App 中设置上限，使用 DG-LAB App 扫描连接页二维码。检查通道、上限和连接状态。刷新二维码会重连。**每次配对后都要主动恢复输出**；仅在角色存活、游戏状态有效且所选通道上限已回报时按 F10。菜单中的“按住测试”会控制真实设备，受同样限制。

### 操作与设置

| 默认键 | 功能 |
| --- | --- |
| F5 / F6 | 开关游戏内菜单 / 显隐 HUD |
| F7 / F8 | 下一波形 / 上一波形 |
| F9 / F10 | 请求停止 / 恢复输出 |

- **界面**：顶栏保存中英文和深浅主题。菜单打开时侧边预览 HUD，关闭后恢复位置与显隐。可原位预览九宫格锚点、偏移、缩放及透明度；改键后以当前绑定为准。
- **事件与映射**：闪光、瓦斯、换弹、击杀平民可分别设置开关、波形、大小及持续时间。换弹按换弹前余弹是否达到阈值判断。掉血按满血 100 折算，再应用增益、受击脉冲、衰减和总上限。误伤队友单独统计，默认不增加强度；开启后每个采样周期的误伤合计一次脉冲。
- **编辑与统计**：选择波形柱调节强度、频率，改名另存，同名覆盖。趋势和排行是软件记录，不是硬件测量。重置须在 3 秒内再次确认，误伤统计也会清空。
- **配置**：[发布默认值](bridge/defaults.json) 为 AB 双通道、上限 73%。本地 `bridge/config.json` 不纳入 Git，旧配置仍可覆盖默认设置，升级后请复核。采样和自动启动见 [Lua 配置](Scripts/config.lua)。

### 工作原理与排查

1. UE4SS 加载 [Lua 入口](Scripts/main.lua)，从本地角色 Tick 约每 100 ms 采样血量、状态与余弹，结合伤害、爆炸和击杀回调。菜单由 [UMG 脚本](Scripts/GameUI.lua) 在游戏内绘制。
2. Lua 和 [Hub](bridge/ron_dg_hub.py) 通过 `%TEMP%` 下的 `RON-DG_*` 文件交换状态、配置、菜单命令和确认。Hub 管理界面通信、心跳及游戏进程监控。
3. [桥接线程](bridge/ron_dg_bridge.py) 处理事件和输出限制，经 WebSocket 中继（默认 `wss://ws.dungeon-lab.cn/`）向 App 发送强度与波形，并接收通道回报。已启用时，血量无效、状态超时、角色或会话切换、所选通道上限无效只会暂停输出；条件恢复后自动继续，不补发旧事件。同一角色从存活变为 0 HP 时，目标在上次发送百分比上增加一次受击脉冲（不超过总上限），1 秒内线性衰减至 0，死亡期间不重复。F9 可打断，急停或重新配对后仍需 F10。软件不能确认断线后硬件的实际状态。

菜单不出现时检查 UE4SS 的 `UE4SS.log` 中 `[RON-DG]` 和 `UMG` 记录；后台问题查看 `%TEMP%\RON-DG_hub.log`。如需退出后台，先停止并在设备端确认，再运行 [退出脚本](退出控制台.bat)。请勿公开二维码、会话标识、个人配置或未经脱敏的日志。游戏更新及不同联机角色可能改变回调行为。

在仓库根目录运行离线回归测试，不需要启动游戏、配对或连接真实设备：

```powershell
python -B -m unittest discover -s tests
```

另可用独立 Lua 5.4 运行 `lua tests/test_ui.lua`。测试验证软件决策与模拟指令，不验证 UE4SS 兼容性、网络送达或设备端保护。许可见 [GPL-3.0-only](LICENSE)，不涵盖第三方游戏、框架、商标或 App。

---

<a id="en"></a>
## English

**v27.3.1 test candidate**: Preserves slider values when limits change, closes the panel and releases held tests when the game reports a pause, and retries brief file conflicts. Esc may not pause multiplayer sessions; use F5 to close the panel. Neither native crash is confirmed fixed. If a crash recurs, save the current UE4SS log before restarting and record your role, actions and loaded mods.

RON-DG is an unofficial integration between *Ready or Not* and DG-LAB Coyote. An in-game menu and HUD show player state, events and device feedback. A separate Python Hub communicates with the device through the DG-LAB app.

> **Closing the menu does not pause the game or stop output.** F9 requests a software stop. A network failure, frozen game or terminated process can prevent delivery. Follow the device manual, set limits in the app first and keep the device's stop control accessible. A percentage is not a current measurement. Defaults do not guarantee safety.

### Installation and first connection

1. Use the Windows game, a compatible [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) build and Python 3 (3.10 or later recommended; standard library only). Check `python --version`. The game, UE4SS, Python and the DG-LAB app are not bundled.
2. Exit the game and any previous Hub. Back up `bridge/config.json` and `bridge/waves/` before upgrading. Copy the repository contents directly into your active UE4SS `Mods/RON-DG/` directory. Check for `Mods/RON-DG/enabled.txt` and `Mods/RON-DG/Scripts/main.lua` without an extra wrapper directory.
3. Launch the game and enter a playable scene. The Hub starts automatically by default. Before pairing, press F5 and check the menu, health display and key bindings.
4. Set limits in the DG-LAB app and scan the QR code on the connection page. Check the selected channels, limits and connection status. Refreshing the QR code reconnects. **Explicitly resume after each pairing.** Press F10 only with a live player, fresh game state and reported limits for the selected channels. **Hold to test** controls real hardware and requires the same conditions.

### Controls and settings

| Default key | Action |
| --- | --- |
| F5 / F6 | Toggle the menu / HUD |
| F7 / F8 | Next / previous waveform |
| F9 / F10 | Request a stop / resume output |

- **Interface:** The top bar saves language and theme. Opening the menu previews the HUD on the side; closing restores its position and visibility. Preview the nine anchors, offsets, scale and opacity in place. Custom bindings override the defaults.
- **Events and mapping:** Configure flash, gas, reload and civilian kills separately: toggle, waveform, level and duration. Reload checks the rounds left before reloading against a threshold. Health loss is normalized to 100 HP before applying gain, hit pulse, decay and the overall cap. Friendly fire is tracked separately. Its optional contribution is off by default and uses one pulse per sample.
- **Editor and stats:** Select a bar to edit level and frequency. Rename to save a copy; the same name overwrites the waveform. Trends and rankings are software records, not hardware measurements. Confirm a reset within three seconds to clear stats, including friendly fire.
- **Configuration:** [Release defaults](bridge/defaults.json) select both channels and a 73% cap. The untracked local `bridge/config.json` can override these settings. Review existing settings after upgrading. See [Lua settings](Scripts/config.lua) for sampling and automatic startup.

### Architecture and diagnostics

1. UE4SS loads the [Lua entry point](Scripts/main.lua). Local player ticks sample health, status and ammunition roughly every 100 ms, complemented by damage, explosion and kill callbacks. [UMG](Scripts/GameUI.lua) draws the in-game interface.
2. Lua and the [Hub](bridge/ron_dg_hub.py) exchange state, settings, commands and acknowledgments using `RON-DG_*` files under `%TEMP%`. The Hub manages UI communication, heartbeat and game process monitoring.
3. The [bridge thread](bridge/ron_dg_bridge.py) processes events and output limits, sends strength and waveform messages through a WebSocket relay (default `wss://ws.dungeon-lab.cn/`) and receives channel feedback from the app. While enabled, invalid health, stale data, a player or session change, or missing or invalid selected channel limits pause output temporarily. It resumes automatically when valid, without replaying events. When the same player goes from positive HP to zero, one hit pulse is added to the last sent percentage, capped at the configured maximum, then fades linearly to zero over one second. This does not repeat while dead. F9 interrupts the fade. After F9 or a new pairing, F10 is still required. Software cannot confirm hardware state after disconnection.

For a missing menu, check `[RON-DG]` and `UMG` entries in `UE4SS.log`. For Hub issues, check `%TEMP%\RON-DG_hub.log`. To exit the Hub, stop output, confirm at the device and then run the [exit script](退出控制台.bat). Keep pairing codes, session identifiers, personal settings and unredacted logs private. Game updates and multiplayer roles may affect callbacks.

Run offline regression tests at the repository root without launching the game or pairing hardware:

```powershell
python -B -m unittest discover -s tests
```

With standalone Lua 5.4, also run `lua tests/test_ui.lua`. Tests check software decisions and simulated messages, not UE4SS compatibility, network delivery or hardware safeguards. The [GPL-3.0-only license](LICENSE) does not cover third-party games, frameworks, trademarks or apps.
