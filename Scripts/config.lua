-- RON-DG 配置
-- 电流上限、增益、衰减、波形可在控制台菜单中实时修改，这里只是启动时的默认值

local Config = {
    -- 轮询间隔（毫秒）。游戏线程读取，不建议低于 50
    POLL_MS = 100,

    -- 强度映射：每掉 1 点血增加多少百分比强度
    GAIN_PER_HP = 0.40,

    -- 单次受击（掉血事件）额外瞬时脉冲，随后随时间回落
    HIT_PULSE = 4.0,

    -- 每秒自动回落的强度百分比
    DECAY_PER_SEC = 5.0,

    -- 绝对强度上限（%）。控制台菜单修改后会热更新覆盖此值
    -- 新手建议 15~30，务必同时在郊狼 APP 内设置强度上限
    MAX_INTENSITY = 30,

    -- 小于该值的血量波动忽略，避免浮点抖动误触发
    MIN_DELTA_HP = 1.0,

    -- 血量读取：优先调用原生函数 pawn:GetCurrentHealth() / GetMaxHealth()
    -- 下面的名字仅作为反射兜底候选（Pawn 属性 / CharacterHealth 组件 / GAS）
    HP_PROP_CANDIDATES = {
        "Health", "CurrentHealth", "HealthValue", "PlayerHealth", "HP",
    },

    -- 强度映射以「满血 = 100」为刻度：若游戏血量上限是 1000，掉 200 会按掉 20 计算

    -- 热键（UE4SS Key 表名，仅支持 F1~F12）；可在控制台「游戏内按键」里随时修改并热同步
    -- F5 打开游戏内管理器（hub 未运行时顺带拉起），F6 显示/隐藏 HUD，F9 关闭输出，F10 恢复，F7/F8 切换波形
    OPEN_MENU_KEY_NAME = "F5",
    TOGGLE_HUD_KEY_NAME = "F6",
    ESTOP_KEY_NAME = "F9",
    RESUME_KEY_NAME = "F10",
    WAVE_NEXT_KEY_NAME = "F7",
    WAVE_PREV_KEY_NAME = "F8",

    -- 游戏启动时自动在后台拉起 hub（设备桥接 + 原生 UMG 数据）
    -- F5 打开游戏内管理器；退出游戏后 hub 自动退出
    AUTO_START_HUB = true,

    -- 仅控制是否用 Multicast_TakeDamage 补充自身受击和伤害类型检测。
    -- 默认仅轮询自身血量。为统计误伤，即使关闭此选项也会尝试注册回调。
    USE_DAMAGE_HOOK = false,

    -- 设为 true 时，进任务后把玩家 Pawn 上所有含 Health/HP 的属性名与值
    -- 写到 UE4SS.log，用于适配游戏版本更新
    DUMP_PROPS = false,

    -- 与桥接器交换状态的文件（默认系统临时目录）
    STATE_FILE = (os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp")
        .. "\\RON-DG_state.json",

    -- 桥接器下发的有效配置（上限/增益/波形列表），每 0.5 秒热同步
    MOD_CONFIG_FILE = (os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp")
        .. "\\RON-DG_mod_config.json",

    -- hub 心跳文件（F5/F6 判断 hub 是否在运行；退出游戏后 hub 自动停掉并删除）
    HUB_HEARTBEAT_FILE = (os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp")
        .. "\\RON-DG_hub.hb",
}

return Config
