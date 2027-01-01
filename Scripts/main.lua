--[[
    RON-DG -- Ready or Not (UE4SS Lua) -> DG-LAB Coyote 3.0
    读取本地玩家掉血，换算为电流强度，通过状态文件交给本地桥接器发送给郊狼 3.0。
    只读游戏状态，不修改血量 / 伤害 / 计分。

    驱动方式：Hook 玩家蓝图 BasePlayer_C:ReceiveTick（与 RecoilOrNot 相同的实机验证方式），
    只在角色自己的 Tick 里读取它，不跨帧保存 UObject，也不递归注册定时器，
    避免切图/销毁角色时访问已释放对象导致游戏崩溃。

    血量来源优先级：
      1) 原生函数 pawn:GetCurrentHealth() / pawn:GetMaxHealth()
      2) CharacterHealth 组件上的血量字段
      3) Pawn 自身反射属性（名字含 Health / HP / Vitality）
      4) GAS AbilitySystemComponent 属性集
]]

local TAG = "[RON-DG]"

local TICK_PATH = "/Game/Blueprints/Characters/BasePlayer.BasePlayer_C:ReceiveTick"
local DAMAGE_PATH = "/Script/ReadyOrNot.ReadyOrNotCharacter:Multicast_TakeDamage"

-- 定位同目录 config.lua，并记录 mod 根目录（用于自动拉起 hub）
local scriptDir = ""
local function loadConfig()
    local source = debug.getinfo(1, "S").source or ""
    local dir = source:match("@?(.*[\\/])")
    if dir then
        scriptDir = dir
        local ok, cfg = pcall(dofile, dir .. "config.lua")
        if ok and type(cfg) == "table" then
            return cfg
        end
        print(TAG .. " config.lua load failed: " .. tostring(cfg))
    end
    local tmp = os.getenv("TEMP") or "C:\\Windows\\Temp"
    return {
        POLL_MS = 100, GAIN_PER_HP = 0.40, HIT_PULSE = 4.0,
        DECAY_PER_SEC = 5.0, MAX_INTENSITY = 73, MIN_DELTA_HP = 1.0,
        OPEN_MENU_KEY_NAME = "F5", TOGGLE_HUD_KEY_NAME = "F6",
        ESTOP_KEY_NAME = "F9", RESUME_KEY_NAME = "F10",
        WAVE_NEXT_KEY_NAME = "F7", WAVE_PREV_KEY_NAME = "F8",
        AUTO_START_HUB = true, DUMP_PROPS = false,
        STATE_FILE = tmp .. "\\RON-DG_state.json",
        MOD_CONFIG_FILE = tmp .. "\\RON-DG_mod_config.json",
        HUB_HEARTBEAT_FILE = tmp .. "\\RON-DG_hub.hb",
    }
end

local Config = loadConfig()
-- 排障/测试时可用全局表覆盖配置项（正式运行时不设置此全局变量）
if type(RON_CONFIG_OVERRIDE) == "table" then
    for k, v in pairs(RON_CONFIG_OVERRIDE) do Config[k] = v end
end
local modRoot = scriptDir:gsub("Scripts[\\/]$", "")   -- .../RON-DG/
if modRoot:match("^%a:") then
    modRoot = modRoot:gsub("/", "\\")
end

-- 游戏内热键（任意按键，可在控制台修改后热同步）
-- 键名直接采用 UE4SS Key 表的键码名（F5 / K / ZERO / SPACE / RETURN / UP_ARROW ...）
local KEY_ALLOWED = {
    "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8",
    "F9", "F10", "F11", "F12", "A", "B", "C", "D",
    "E", "F", "G", "H", "I", "J", "K", "L",
    "M", "N", "O", "P", "Q", "R", "S", "T",
    "U", "V", "W", "X", "Y", "Z", "ZERO", "ONE",
    "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE",
    "NUM_ZERO", "NUM_ONE", "NUM_TWO", "NUM_THREE", "NUM_FOUR", "NUM_FIVE", "NUM_SIX", "NUM_SEVEN",
    "NUM_EIGHT", "NUM_NINE", "MULTIPLY", "ADD", "SEPARATOR", "SUBTRACT", "DECIMAL", "DIVIDE",
    "SPACE", "RETURN", "TAB", "ESCAPE", "BACKSPACE", "DEL", "INS", "HOME",
    "END", "PAGE_UP", "PAGE_DOWN", "CAPS_LOCK", "NUM_LOCK", "SCROLL_LOCK", "PAUSE", "PRINT_SCREEN",
    "APPS", "LEFT_ARROW", "UP_ARROW", "RIGHT_ARROW", "DOWN_ARROW", "OEM_ONE", "OEM_PLUS", "OEM_COMMA",
    "OEM_MINUS", "OEM_PERIOD", "OEM_TWO", "OEM_THREE", "OEM_FOUR", "OEM_FIVE", "OEM_SIX", "OEM_SEVEN",
    "OEM_EIGHT", "OEM_102",
}
for _, k in ipairs(KEY_ALLOWED) do KEY_ALLOWED[k] = true end
local function normKey(v, default)
    if type(v) == "string" then
        v = string.upper(v)
        if KEY_ALLOWED[v] then return v end
    end
    return default
end
-- 前向声明：按需注册按键绑定（onHotkey 定义后赋值）
local registerHotkeyKey = nil
local hotkeys = {
    open_menu = normKey(Config.OPEN_MENU_KEY_NAME, "F5"),
    toggle_hud = normKey(Config.TOGGLE_HUD_KEY_NAME, "F6"),
    estop = normKey(Config.ESTOP_KEY_NAME, "F9"),
    resume = normKey(Config.RESUME_KEY_NAME, "F10"),
    wave_next = normKey(Config.WAVE_NEXT_KEY_NAME, "F7"),
    wave_prev = normKey(Config.WAVE_PREV_KEY_NAME, "F8"),
}

-- 运行态（只保存数值与字符串，不长期持有 UObject）
local lastHp = nil
local healthProp = nil
local maxHp = nil
local lastPawnAddr = nil
local currentPawnAddr = nil      -- 仅数字地址，供受击 Hook 匹配本地玩家
local currentIntensity = 0.0
local pendingHookDamage = 0.0
local estop = false
local lastSampleTime = 0
local sampleStamp, pawnEpoch = 0, 0
local dumpedForPawn = false
local modCfg = {}
local modCfgText = ""
local currentWave = nil
local waveNames = {}
local lastModSync = 0
local lastNotFoundLog = -1000
local lastMaxLogged = nil

-- 会话统计：由 Lua 自己累计（真实受击事件 = 达到 MIN_DELTA_HP 的伤害），
-- 以累计值形式写进状态文件，桥接器只做差值，避免 100ms 采样丢事件导致漏计。
local statHits = 0
local statDmgTotal = 0.0
local friendlyTotal, pendingFriendly = 0, 0

-- 特殊事件（闪光弹 / 催泪瓦斯 / 换弹癌）：累计计数器，桥接器看到计数器增加即触发
local evCount = { flash = 0, gas = 0, reload = 0, civilian = 0 }
local evCfg = { flash = false, gas = false, reload = false, civilian = false, threshold = 15.0 }
local evLast = { flash = -1000, gas = -1000, reload = -1000, civilian = -1000 }
-- 本次游戏会话标识（Lua 随游戏启动加载一次；桥接器据此在重启游戏时重置完整记录/统计）
local sessionId = os.time()
-- 事件冷却（秒）：同一事件重复触发的最小间隔。
-- flash/gas 的持续状态周期默认取「事件时长 × 0.7」（默认时长 1.2s / 2.0s -> 0.85s / 1.4s），
-- 桥接器通过 mod_config 的 ev_flash_dur / ev_gas_dur 下发实际时长后热更新，
-- 这样一直被闪 / 一直待在瓦斯里时，每次新触发都赶在上一次到期前续上，输出不断档。
-- 换弹癌冷却 1.2s 防重复判定。
local evCooldown = { flash = 0.85, gas = 1.4, reload = 1.2, civilian = 0.5 }
local flashOn = false
local gasOn = false
local gasClearAt = 0.0
local reloadHeld = false
local reloadHandled = false
local reloadPrimed = false
local lastAmmoVal = nil
local lastAmmoItem = nil
local magWeaponClass = nil
local baseWeaponClass = nil
local dmgClassLogged = {}
local dmgClassLogCount = 0


local lastNotedAmmo = 0      -- 触发换弹癌时的余弹数，随状态文件上报给桥接器显示

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function isLive(u)
    if not u then return false end
    local ok, valid = pcall(function() return u:IsValid() end)
    return ok and valid == true
end

local function addrOf(u)
    if not u then return nil end
    local ok, a = pcall(function() return u:GetAddress() end)
    if ok and a ~= nil then return a end
    return nil
end

-- UE4SS 的 hook 参数常是带 :get() 的包装对象，拆成真正的 UObject / 数值
local function unwrap(v)
    if v == nil then return nil end
    local t = type(v)
    if t == "userdata" or t == "table" then
        local ok, inner = pcall(function() return v:get() end)
        if ok and inner ~= nil then return inner end
    end
    return v
end

-- 把 UE4SS 反射出来的值（number / FGameplayAttributeData / 结构体）转成数字
local function toNumber(v)
    if type(v) == "number" then return v end
    if type(v) ~= "userdata" and type(v) ~= "table" then return nil end
    for _, key in ipairs({ "CurrentValue", "BaseValue", "Value", "Current", "Base" }) do
        local ok, sub = pcall(function() return v[key] end)
        if ok and type(sub) == "number" then return sub end
    end
    for _, fn in ipairs({ "GetCurrentValue", "GetBaseValue" }) do
        local ok, getter = pcall(function() return v[fn] end)
        if ok and type(getter) == "function" then
            local ok2, num = pcall(getter, v)
            if ok2 and type(num) == "number" then return num end
        end
    end
    return nil
end

local function asHealth(v)
    local n = toNumber(v)
    if n and n >= 0 and n <= 1000000 then return n end
    return nil
end

local function propName(p)
    local ok, fn = pcall(function() return p:GetFName() end)
    if not ok or not fn then return nil end
    if type(fn) == "string" then return fn end
    local ok2, s = pcall(function() return fn:ToString() end)
    if ok2 and type(s) == "string" then return s end
    return nil
end

-- 反射扫描：找出所有名字像血量的属性，供兜底探测与日志诊断
local function collectHealthPropNames(obj)
    local names = {}
    local seen = {}
    local function add(n)
        if n and not seen[n] then
            seen[n] = true
            names[#names + 1] = n
        end
    end
    local cands = Config.HP_PROP_CANDIDATES or {}
    for _, n in ipairs(cands) do add(n) end

    local ok, cls = pcall(function() return obj:GetClass() end)
    if not ok or not cls then return names end
    local depth = 0
    while cls and depth < 8 do
        depth = depth + 1
        local okc, live = pcall(function() return cls:IsValid() end)
        if not okc or not live then break end

        pcall(function()
            cls:ForEachProperty(function(prop)
                local n = propName(prop)
                if n then
                    local low = n:lower()
                    if low:find("health", 1, true) or low:find("vitality", 1, true)
                        or low == "hp" or low:find("_hp", 1, true) or low:find("hp_", 1, true) then
                        add(n)
                    end
                end
            end)
        end)

        local okp, parent = pcall(function() return cls:GetSuperStruct() end)
        if not okp or not parent then break end
        cls = parent
    end
    return names
end

-- 1) 原生函数：ReadyOrNotCharacter:GetCurrentHealth() / GetMaxHealth()
local function readNativeHealth(pawn)
    local ok, hp = pcall(function() return pawn:GetCurrentHealth() end)
    if ok then
        local n = asHealth(hp)
        if n then
            local mx = nil
            local okm, m = pcall(function() return pawn:GetMaxHealth() end)
            if okm then mx = asHealth(m) end
            return n, mx
        end
    end
    return nil, nil
end

-- 从一个对象上读取血量数值（反射字段）
local function readFromObject(obj, prefix)
    if not obj then return nil, nil end
    local names = collectHealthPropNames(obj)
    for _, name in ipairs(names) do
        local ok, val = pcall(function() return obj[name] end)
        if ok then
            local num = asHealth(val)
            if num then return num, prefix .. name end
        end
    end
    return nil, nil
end

local function readAnyHealth(pawn)
    -- 1) 原生血量函数（Ready or Not 实际使用的方式，最可靠）
    local hp, mx = readNativeHealth(pawn)
    if hp then return hp, "GetCurrentHealth()", mx end

    -- 2) CharacterHealth 组件（各部位血量 / 躯干血量挂在这里）
    local okc, comp = pcall(function() return pawn.CharacterHealth end)
    if okc and comp and isLive(comp) then
        local chp, cname = readFromObject(comp, "CharacterHealth.")
        if chp then return chp, cname, mx end
    end

    -- 3) Pawn 自身反射属性
    local php, pname = readFromObject(pawn, "pawn.")
    if php then return php, pname, mx end

    -- 4) GAS: AbilitySystemComponent 属性集
    local asc = nil
    for _, key in ipairs({ "AbilitySystemComponent", "GetAbilitySystemComponent" }) do
        local ok, v = pcall(function() return pawn[key] end)
        if ok and isLive(v) then
            asc = v
            break
        end
        if ok and type(v) == "function" then
            local ok2, v2 = pcall(function() return v(pawn) end)
            if ok2 and isLive(v2) then
                asc = v2
                break
            end
        end
    end
    if asc then
        local ahp, aname = readFromObject(asc, "ASC.")
        if ahp then return ahp, aname, mx end
    end
    return nil, nil, nil
end

local function dumpPropsOnce(pawn)
    if not Config.DUMP_PROPS or dumpedForPawn then return end
    dumpedForPawn = true
    print(TAG .. " === HEALTH PROP DUMP (start) ===")
    local okh, hp = pcall(function() return pawn:GetCurrentHealth() end)
    local okm, mx = pcall(function() return pawn:GetMaxHealth() end)
    print(string.format("%s   GetCurrentHealth()=%s (ok=%s)  GetMaxHealth()=%s (ok=%s)",
        TAG, tostring(hp), tostring(okh), tostring(mx), tostring(okm)))
    local function dumpObject(obj, label)
        for _, n in ipairs(collectHealthPropNames(obj)) do
            local ok, v = pcall(function() return obj[n] end)
            local num = ok and toNumber(v) or nil
            print(string.format("%s   %s.%s = %s (numeric=%s)", TAG, label, n, tostring(v), tostring(num)))
        end
    end
    dumpObject(pawn, "pawn")
    local okc, comp = pcall(function() return pawn.CharacterHealth end)
    if okc and comp and isLive(comp) then dumpObject(comp, "CharacterHealth") end
    print(TAG .. " === HEALTH PROP DUMP (end) ===")
end

-- 热键和配置更新也会写状态，但只能由游戏采样刷新 ts。
local function writeState(hp, damage)
    local path = Config.STATE_FILE
    local tmp = path .. ".tmp"
    local hpStr = hp and string.format("%.2f", hp) or "null"
    local maxStr = maxHp and string.format("%.2f", maxHp) or "null"
    local waveStr = currentWave
        and ('"' .. currentWave:gsub('["\\]', '\\%0') .. '"')
        or "null"
    local payload = string.format(
        '{"intensity":%.2f,"hp":%s,"max":%s,"damage":%.2f,"estop":%s,"wave":%s,"ts":%d,'
        .. '"hits":%d,"dmg_total":%.2f,"ev_flash":%d,"ev_gas":%d,"ev_reload":%d,'
        .. '"ev_ammo":%d,"ev_civilian":%d,"session":%d,"pawn_epoch":%d,"friendly_damage":%.2f}\n',
        currentIntensity, hpStr, maxStr, damage, tostring(estop), waveStr, sampleStamp,
        statHits, statDmgTotal, evCount.flash, evCount.gas, evCount.reload,
        lastNotedAmmo, evCount.civilian, sessionId, pawnEpoch, friendlyTotal
    )
    local f = io.open(tmp, "w")
    if not f then
        print(TAG .. " cannot write state file: " .. tostring(path))
        return
    end
    local written = f:write(payload)
    if not f:close() or not written then
        print(TAG .. " cannot finish state file: " .. tmp)
        return
    end
    -- 部分 Windows 运行库不能直接覆盖，读取端会短暂重试。
    local renamed = os.rename(tmp, path)
    if not renamed and os.remove(path) then
        renamed = os.rename(tmp, path)
    end
    if not renamed then
        -- 杀软/索引器短暂占用时改名可能失败：退回直接写目标文件，避免状态文件丢失
        local f2 = io.open(path, "w")
        if f2 then
            f2:write(payload)
            f2:close()
            os.remove(tmp)
        end
    end
end

-- 解析桥接器下发的扁平 JSON 配置（免第三方 json 库）
local function parseSimpleJson(text)
    local out = {}
    for k, v in text:gmatch('"([%w_]+)"%s*:%s*([^,%}]+)') do
        v = v:match('^%s*(.-)%s*$')
        if v:sub(1, 1) == '"' then
            out[k] = v:sub(2, -2)
        elseif tonumber(v) then
            out[k] = tonumber(v)
        elseif v == "true" then
            out[k] = true
        elseif v == "false" then
            out[k] = false
        end
    end
    return out
end

local function syncModConfig()
    local f = io.open(Config.MOD_CONFIG_FILE, "r")
    if not f then return end
    local text = f:read("*a")
    f:close()
    if not text or text == modCfgText then return end
    modCfgText = text
    local ok, parsed = pcall(parseSimpleJson, text)
    if not ok or type(parsed) ~= "table" then return end
    modCfg = parsed
    waveNames = {}
    local list = text:match('"wave_names"%s*:%s*%[(.-)%]')
    if list then
        for n in list:gmatch('"([^"]+)"') do
            waveNames[#waveNames + 1] = n
        end
    end
    if parsed.wave_name and parsed.wave_name ~= currentWave then
        currentWave = parsed.wave_name
        print(TAG .. " wave synced from menu: " .. currentWave)
        writeState(lastHp, 0)
    end
    if parsed.max_intensity and parsed.max_intensity ~= lastMaxLogged then
        lastMaxLogged = parsed.max_intensity
        print(TAG .. " max intensity synced: " .. tostring(parsed.max_intensity) .. "%")
    end
    local function truthy(v)
        return v == true or v == 1 or v == "1" or v == "true"
    end
    local wasReload = evCfg.reload
    evCfg.flash = truthy(parsed.ev_flash)
    evCfg.gas = truthy(parsed.ev_gas)
    evCfg.reload = truthy(parsed.ev_reload)
    local civilianEnabled = truthy(parsed.ev_civilian)
    if civilianEnabled ~= evCfg.civilian then
        print(TAG .. " civilian feedback enabled=" .. tostring(civilianEnabled))
    end
    evCfg.civilian = civilianEnabled
    if evCfg.reload and not wasReload then
        reloadPrimed = false   -- 启用换弹检测时先对齐当前状态，避免旧标志造成误触发
    end
    local th = tonumber(parsed.reload_threshold)
    if th and th >= 0 then evCfg.threshold = th end
    -- 持续状态事件的重复周期跟随游戏内里设置的事件时长（×0.7），保证输出不断档
    do
        local fd = tonumber(parsed.ev_flash_dur)
        if fd and fd >= 0.2 then
            local p = clamp(fd * 0.7, 0.25, 8.0)
            if evCooldown.flash ~= p then
                evCooldown.flash = p
                print(string.format("%s repeat period: flash %.2fs", TAG, p))
            end
        end
        local gd = tonumber(parsed.ev_gas_dur)
        if gd and gd >= 0.2 then
            local p = clamp(gd * 0.7, 0.25, 8.0)
            if evCooldown.gas ~= p then
                evCooldown.gas = p
                print(string.format("%s repeat period: gas %.2fs", TAG, p))
            end
        end
    end
    -- 热键同步（游戏内「游戏内按键」修改后实时生效）
    local keyMap = {
        key_open_menu = "open_menu", key_toggle_hud = "toggle_hud",
        key_estop = "estop", key_resume = "resume",
        key_wave_next = "wave_next", key_wave_prev = "wave_prev",
    }
    for field, action in pairs(keyMap) do
        local v = normKey(parsed[field], nil)
        if v and hotkeys[action] ~= v then
            if registerHotkeyKey == nil or registerHotkeyKey(v) then
                hotkeys[action] = v
                print(TAG .. " hotkey synced: " .. action .. " -> " .. v)
            else
                print(TAG .. " hotkey sync skipped (key not in UE4SS Key table): " .. action .. " -> " .. tostring(v))
            end
        end
    end
end

-- ============================================================================
-- 特殊事件检测：闪光弹 / 催泪瓦斯 / 换弹癌（均为可选，由控制台开关）
-- ============================================================================
local function bumpEvent(kind, now)
    if not evCfg[kind] then return end
    if now - (evLast[kind] or -1000) < (evCooldown[kind] or 1.0) then return end
    evLast[kind] = now
    evCount[kind] = (evCount[kind] or 0) + 1
    print(string.format("%s event: %s (#%d)", TAG, kind, evCount[kind]))
end

-- 伤害类型类名链（如 BP_Damage_Flashbang<StunDamage<DamageType），用于区分闪/瓦斯/爆炸
local function classChainNames(c)
    if not c then return nil end
    local chain = {}
    for _ = 1, 8 do
        local okN, fn = pcall(function() return c:GetFName() end)
        if not okN or not fn then break end
        local name = nil
        if type(fn) == "string" then
            name = fn
        else
            local okS, s = pcall(function() return fn:ToString() end)
            if okS and type(s) == "string" then name = s end
        end
        if not name or name == "" then break end
        chain[#chain + 1] = name
        local okP, parent = pcall(function() return c:GetSuperStruct() end)
        if not okP or not parent then break end
        c = parent
    end
    if #chain == 0 then return nil end
    local label = table.concat(chain, "<")
    local key = label:lower()
    if not dmgClassLogged[key] then
        dmgClassLogged[key] = true
        if dmgClassLogCount < 16 then
            dmgClassLogCount = dmgClassLogCount + 1
            print(TAG .. " damage class: " .. label)
        end
    end
    return key
end

local function classifyDamage(c)
    local key = classChainNames(c)
    if not key then return nil end
    if key:find("flash", 1, true) or key:find("bang", 1, true) or key:find("thunder", 1, true) then
        return "flash"
    end
    if key:find("gas", 1, true) or key:find("toxic", 1, true) or key:find("tear", 1, true) then
        return "gas"
    end
    return nil
end

-- ============================================================================
-- 拌雷 / 击杀平民检测（注册 Hook，不依赖默认关闭的受击 Hook）
-- ============================================================================
local lastBlastAt = {}       -- 爆炸 Actor 地址 -> 上次处理时间（Detonate + Multicast 双回调去重）
local mineGuardUntil = 0.0   -- 拌雷/地雷爆炸后的短暂窗口：窗口内掉血（含秒杀）不计入受击输出与统计
local civClassLookup = nil
local civClassTried = false

local function classNameOf(o)
    if not o then return "" end
    local ok, cls = pcall(function() return o:GetClass() end)
    if not ok or not cls then return "" end
    local n = propName(cls)
    return (n or ""):lower()
end

local function isCivilianActor(actor)
    if not actor then return false end
    if not civClassTried then
        civClassTried = true
        if type(StaticFindObject) == "function" then
            local ok, obj = pcall(StaticFindObject, "/Script/ReadyOrNot.CivilianCharacter")
            if ok and obj then civClassLookup = obj end
        end
    end
    if civClassLookup then
        local ok, r = pcall(function() return actor:IsA(civClassLookup) end)
        if ok and r == true then return true end
    end
    local nm = classNameOf(actor)
    return nm:find("civilian", 1, true) ~= nil or nm:find("hostage", 1, true) ~= nil
end

local function onMineDetonation(selfArg)
    local actor = unwrap(selfArg)
    local now = os.clock()
    local addr = addrOf(actor)
    local cls = classNameOf(actor)
    if addr then
        local t = lastBlastAt[addr]
        if t and now - t < 1.0 then return end
        lastBlastAt[addr] = now
    end
    if cls == "" then return end
    if cls:find("fieldmine", 1, true) or cls:find("mine", 1, true) then
        mineGuardUntil = math.max(mineGuardUntil, now + 0.8)
        print(TAG .. " field mine blast ignored: " .. cls)
        return
    end
end

local function onCivilianKilled(victimActor, killerActor)
    if not isCivilianActor(victimActor) then return end
    local ka = addrOf(killerActor)
    if currentPawnAddr and ka and ka == currentPawnAddr then
        if not evCfg.civilian then
            print(TAG .. " civilian kill ignored: event disabled")
            return
        end
        bumpEvent("civilian", os.clock())
    end
end

local function registerEventHooks()
    if type(RegisterHook) ~= "function" then return end
    local function bind(path, fn)
        local ok, err = pcall(RegisterHook, path, fn)
        if ok then
            print(TAG .. " event hook registered: " .. path)
        else
            print(TAG .. " event hook unavailable: " .. path .. " (" .. tostring(err) .. ")")
        end
    end
    for _, fnName in ipairs({ "Multicast_DetonationEffects", "Detonate" }) do
        bind("/Script/ReadyOrNot.BaseGrenade:" .. fnName, function(selfArg) onMineDetonation(selfArg) end)
    end
    -- 击杀平民：先看受害者 KilledBy 是否本地玩家；再用 CoopGM:AIKilled 的击杀者兜底
    bind("/Script/ReadyOrNot.ReadyOrNotCharacter:Multicast_OnKilled", function(selfArg)
        local victim = unwrap(selfArg)
        if not isCivilianActor(victim) then return end
        local killer = nil
        local ok, by = pcall(function() return victim.KilledBy end)
        if ok then killer = unwrap(by) end
        onCivilianKilled(victim, killer)
    end)
    bind("/Script/ReadyOrNot.CoopGM:AIKilled", function(selfArg, instArg, killedArg)
        onCivilianKilled(unwrap(killedArg), unwrap(instArg))
    end)
end
registerEventHooks()

local function findClassObject(path)
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, obj = pcall(StaticFindObject, path)
    if ok and obj then return obj end
    return nil
end

local function pollFlash(pawn, now)
    local on = false
    local ok, v = pcall(function() return pawn:IsCurrentlyFlashed() end)
    if ok and v == true then on = true end
    if not on then
        local ok2, v2 = pcall(function() return pawn:IsStunnedWith(3) end)
        if ok2 and v2 == true then on = true end
    end
    if on then
        local last = evLast.flash or -1000
        if not flashOn then
            flashOn = true
            -- 新的一次闪光（上升沿）：只要离上次超过 0.5 秒就立即触发，不等待冷却；
            -- 0.5 秒门槛防止 IsCurrentlyFlashed 状态抖动时每 100ms 连发。
            if now - last >= 0.5 then evLast.flash = -1000 end
        end
        -- 持续被闪 / 连续吃闪：冷却（evCooldown.flash）到了就再次触发
        bumpEvent("flash", now)
    else
        flashOn = false
    end
end

local function pollGas(pawn, now)
    local on = false
    local ok, v = pcall(function() return pawn:IsCurrentlyGassed() end)
    if ok and v == true then on = true end
    if not on then
        local ok2, v2 = pcall(function() return pawn:IsStunnedWith(2) end)
        if ok2 and v2 == true then on = true end
    end
    if not on then
        local ok3, v3 = pcall(function() return pawn:IsStunnedWith(9) end)
        if ok3 and v3 == true then on = true end
    end
    if not on then
        local ok4, pp = pcall(function() return pawn.PlayerPostProcessingComp end)
        if ok4 and pp then
            local ok5, v5 = pcall(function() return pp:IsToxicGassed() end)
            if ok5 and v5 == true then on = true end
        end
    end
    if on then
        gasClearAt = now + 1.5
        local last = evLast.gas or -1000
        if not gasOn then
            gasOn = true
            -- 新的一次进入瓦斯（上升沿）：离上次超过 0.5 秒就立即触发
            if now - last >= 0.5 then evLast.gas = -1000 end
        end
        -- 一直待在瓦斯里：每过一个冷却（evCooldown.gas）再触发一次，而不是只响一次
        bumpEvent("gas", now)
    elseif gasOn and now >= gasClearAt then
        gasOn = false
    end
end

-- 读当前手持武器的弹匣余弹：返回 (武器地址, 余弹 或 nil, 是否武器)
local function readEquippedAmmo(pawn)
    local okI, item = pcall(function() return pawn:GetEquippedItem() end)
    item = okI and unwrap(item) or nil
    if not item then return nil, nil, false end
    local addr = addrOf(item)
    -- 拿不到地址说明包装对象已失效（换弹/切换武器时旧物品被回收），不要再对它调用任何方法
    if not addr or addr == 0 then return nil, nil, false end
    local hasClassInfo = (magWeaponClass ~= nil) or (baseWeaponClass ~= nil)
    local isWeapon = not hasClassInfo
    if not isWeapon then
        if magWeaponClass then
            local okA, r = pcall(function() return item:IsA(magWeaponClass) end)
            if okA and r == true then isWeapon = true end
        end
        if not isWeapon and baseWeaponClass then
            local okB, r = pcall(function() return item:IsA(baseWeaponClass) end)
            if okB and r == true then isWeapon = true end
        end
    end
    if not isWeapon then return addr, nil, false end
    local okG, n = pcall(function() return item:GetAmmo() end)
    if okG and type(n) == "number" and n >= 0 and n < 100000 then
        return addr, n, true
    end
    return addr, nil, true
end

local function pollReload(pawn, now)
    local addr, ammo, isWeapon = readEquippedAmmo(pawn)
    if not isWeapon then
        lastAmmoItem, lastAmmoVal, reloadHandled, reloadHeld = nil, nil, false, false
        return
    end
    local flag = false
    local okR, rv = pcall(function() return pawn:IsReloading() end)
    if okR and rv == true then flag = true end

    if not reloadPrimed then
        -- 启用检测时先对齐当前状态：已经在进行中的换弹不算新触发
        reloadPrimed = true
        lastAmmoItem, lastAmmoVal = addr, ammo
        reloadHeld = flag
        reloadHandled = false
        return
    end

    if addr ~= lastAmmoItem then
        lastAmmoItem, lastAmmoVal = addr, ammo
        reloadHandled = false
    end
    local prev = lastAmmoVal

    -- 1) 换弹开始（标志上升沿）：此刻弹匣剩余子弹数就是判断依据
    if flag and not reloadHeld then
        reloadHeld = true
        if ammo ~= nil then
            reloadHandled = true
            if ammo >= evCfg.threshold then
                lastNotedAmmo = math.floor(ammo)
                bumpEvent("reload", now)
            end
        end
    end
    -- 2) 余弹上升 = 新弹匣装上（游戏标志有时会挂住不清，靠这个兜底）
    if ammo ~= nil and prev ~= nil then
        if ammo > prev then
            if not reloadHandled then
                reloadHandled = true
                if prev >= evCfg.threshold then
                    lastNotedAmmo = math.floor(prev)
                    bumpEvent("reload", now)
                end
            end
        elseif ammo < prev then
            reloadHandled = false   -- 开火消耗了子弹，下一次换弹重新判定
        end
        lastAmmoVal = ammo
    elseif ammo ~= nil then
        lastAmmoVal = ammo
    end
    -- 3) 换弹标志复位
    if not flag then
        reloadHeld = false
        if ammo ~= nil and prev ~= nil and ammo <= prev then
            reloadHandled = false
        end
    end
end

magWeaponClass = findClassObject("/Script/ReadyOrNot.BaseMagazineWeapon")
baseWeaponClass = findClassObject("/Script/ReadyOrNot.BaseWeapon")

local lastClassLookup = -1000
local function pollEvents(pawn, now)
    if magWeaponClass == nil and now - lastClassLookup >= 5 then
        lastClassLookup = now
        magWeaponClass = findClassObject("/Script/ReadyOrNot.BaseMagazineWeapon")
        baseWeaponClass = findClassObject("/Script/ReadyOrNot.BaseWeapon")
    end
    if evCfg.flash then pollFlash(pawn, now) else flashOn = false end
    if evCfg.gas then pollGas(pawn, now) else gasOn = false end
    if evCfg.reload then
        pollReload(pawn, now)
    else
        reloadHeld, reloadHandled, reloadPrimed = false, false, false
        lastAmmoItem, lastAmmoVal = nil, nil
    end
end

local function resetOutput()
    currentIntensity, pendingHookDamage, pendingFriendly = 0, 0, 0
end

local function invalidateSample()
    resetOutput()
    healthProp, lastHp, maxHp, sampleStamp = nil, nil, nil, 0
    writeState(nil, 0)
end

-- 每个采样周期的核心逻辑；pawn 是当前 tick 的角色
local function sample(pawn, dt)
    local now = os.clock()
    local friendly = pendingFriendly
    pendingFriendly = 0

    if now - lastModSync >= 0.5 then
        lastModSync = now
        syncModConfig()
    end

    local addr = addrOf(pawn)
    currentPawnAddr = addr
    if not addr or addr == 0 then return invalidateSample() end
    if lastPawnAddr ~= addr then
        -- 换了角色 / 新任务 / 重生：重置基线，不把满血误算成掉血
        pawnEpoch = pawnEpoch + 1
        lastPawnAddr = addr
        friendly = 0
        healthProp = nil
        lastHp = nil
        maxHp = nil
        pendingHookDamage = 0.0
        currentIntensity = 0.0
        dumpedForPawn = false
        -- 事件检测状态随角色重置，避免跨任务残留
        flashOn, gasOn = false, false
        gasClearAt = 0.0
        reloadHeld, reloadHandled, reloadPrimed = false, false, false
        lastAmmoItem, lastAmmoVal = nil, nil
    end
    dumpPropsOnce(pawn)

    local hp, source, mx = readAnyHealth(pawn)
    if not hp then
        if now - lastNotFoundLog >= 3 then
            lastNotFoundLog = now
            print(TAG .. " health property not found; waiting (set DUMP_PROPS=true in config.lua to inspect)")
        end
        return invalidateSample()
    end
    if mx and mx > 0 then maxHp = mx end

    if source ~= healthProp then
        healthProp = source
        lastHp = hp
        print(TAG .. " health source resolved: " .. source
            .. " (hp=" .. string.format("%.1f", hp)
            .. (maxHp and (" max=" .. string.format("%.1f", maxHp)) or "") .. ")")
    end

    local delta = 0.0
    if lastHp then
        delta = math.max(0, lastHp - hp)
    end
    lastHp = hp

    -- 血量下降与受击 Hook 取较大值，避免同一击重复计入
    local hookDmg = pendingHookDamage
    pendingHookDamage = 0.0

    -- 把数值统一折算到「满血 = 100」的刻度，换游戏血量上限也不用改参数
    local scale = 1.0
    if maxHp and maxHp > 0 then scale = 100.0 / maxHp end
    local hpDmg = delta * scale
    local hookScaled = hookDmg * scale
    local minDelta = Config.MIN_DELTA_HP or 0
    if hpDmg < minDelta then hpDmg = 0 end
    local damage = math.max(hpDmg, hookScaled)
    -- 拌雷/地雷爆炸窗口内：掉血（含秒杀）不计入受击输出与统计
    if now < mineGuardUntil then
        if damage > 0 then
            print(string.format("%s damage from field mine ignored: %.1f", TAG, damage))
        end
        damage = 0
    end

    local gain = modCfg.gain_per_hp or Config.GAIN_PER_HP or 0.4
    local pulse = modCfg.hit_pulse or Config.HIT_PULSE or 4.0
    local decay = modCfg.decay_per_sec or Config.DECAY_PER_SEC or 5.0
    local maxInt = modCfg.max_intensity or Config.MAX_INTENSITY

    if not estop and hp > 0 then
        if modCfg.friendly_fire == 1 and friendly > 0 and friendly >= minDelta then
            currentIntensity = currentIntensity + friendly * gain + pulse
        end
        if damage > 0 and damage >= minDelta then
            currentIntensity = currentIntensity + damage * gain + pulse
        end
        currentIntensity = currentIntensity - decay * dt
        currentIntensity = clamp(currentIntensity, 0, maxInt)
    else
        -- 关闭输出或玩家倒地：立即归零
        currentIntensity = 0.0
        pendingHookDamage = 0.0
    end

    if damage > 0 then
        print(string.format("%s damage=%.1f hp=%.1f/%.1f intensity=%.1f%%",
            TAG, damage, hp, maxHp or 100, currentIntensity))
    end
    -- 会话统计：与增加强度的受击事件保持同一口径（过滤 0.x 的流血/灼烧小抖动）
    if damage >= minDelta then
        statHits = statHits + 1
        statDmgTotal = statDmgTotal + damage
    end
    -- 特殊事件检测放在 writeState 之前，计数器同一帧写进状态文件
    pollEvents(pawn, now)
    sampleStamp = os.time()
    writeState(hp, damage)
end

-- 误伤与自身血量分开累计。仅在本地玩家造成伤害时检查目标，不保存 UObject。
if RegisterHook then
    local function onTakeDamage(selfArg, dmgArg, isPointArg, dtypeArg, instArg)
        if not currentPawnAddr then return end
        local actor = unwrap(selfArg)
        local a = addrOf(actor)
        if not a then return end
        local d = unwrap(dmgArg)
        if a ~= currentPawnAddr then
            if addrOf(unwrap(instArg)) ~= currentPawnAddr then return end
            if type(d) ~= 'number' or not (d > 0 and d < 1000000) then return end
            local name = classNameOf(actor)
            if name:find('trailer',1,true) or isCivilianActor(actor) then return end
            if not name:find('swat',1,true) then
                local ok, player = pcall(function() return actor:IsPlayerControlled() end)
                if not ok or player ~= true then return end
            end
            local _, mx = readNativeHealth(actor)
            local amount = math.min(100, d * 100 / ((mx and mx > 0) and mx or (maxHp or 100)))
            friendlyTotal = friendlyTotal + amount
            if modCfg.friendly_fire == 1 and not estop then pendingFriendly = pendingFriendly + amount end
            print(string.format('%s friendly fire: %s %.2f HP total=%.2f',TAG,name,amount,friendlyTotal))
            return
        end
        if Config.USE_DAMAGE_HOOK == false then return end
        if type(d) == "number" and d > 0 and d < 1000000 then
            pendingHookDamage = pendingHookDamage + d
        end
        -- 通过伤害类型类名区分：闪光弹 / 催泪瓦斯（其余为普通枪伤）
        local cls = unwrap(dtypeArg)
        if cls then
            local okC, kind = pcall(classifyDamage, cls)
            if okC and kind then
                bumpEvent(kind, os.clock())
            end
        end
    end
    local ok = pcall(RegisterHook, DAMAGE_PATH, onTakeDamage)
    if ok then
        print(TAG .. " TakeDamage hook registered (ReadyOrNotCharacter:Multicast_TakeDamage)")
    else
        print(TAG .. " TakeDamage hook unavailable; relying on health polling")
    end
end

-- 主循环：挂在玩家角色 Tick 上（角色存活时才会被调用）
-- 注意：mod 在标题界面就加载了，此时 BasePlayer 蓝图尚未加载，RegisterHook 会失败；
-- 所以必须等蓝图加载后重试，直到注册成功（否则血量永远不会被采样）。
local tickHookEpoch = 0
local tickHookFnAddr = nil
local tickHookInstalled = false
local lastHookFailLog = -1000

local function currentTickFnAddr()
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, obj = pcall(StaticFindObject, TICK_PATH)
    if not ok or not obj then return nil end
    local okA, a = pcall(function() return obj:GetAddress() end)
    if okA and type(a) == "number" and a ~= 0 then return a end
    return nil
end

local function installTickHook()
    local owner = tickHookEpoch + 1
    local ok, pre, post = pcall(RegisterHook, TICK_PATH, function(context, deltaArg)
        if owner ~= tickHookEpoch then return end
        -- 先节流、再做任何 UObject 调用：非采样帧直接返回，
        -- 把每帧都要走的 Lua↔UE4SS 交互（IsLocallyControlled 等）降到 10 次/秒，减少崩溃面
        local now = os.clock()
        local minGap = (Config.POLL_MS or 100) / 1000.0
        local prev = lastSampleTime
        if prev > 0 and (now - prev) < minGap then return end
        local pawn = unwrap(context)
        if not pawn then return end
        local okCtrl, mine = pcall(function() return pawn:IsLocallyControlled() end)
        if not okCtrl or not mine then return end

        lastSampleTime = now
        local dt = prev > 0 and clamp(now - prev, 0, 1.0) or 0.0

        local okRun, errRun = pcall(sample, pawn, dt)
        if not okRun then
            print(TAG .. " tick error: " .. tostring(errRun))
            invalidateSample()
        end
    end)
    if not ok then
        return false, tostring(pre)
    end
    tickHookEpoch = owner
    tickHookInstalled = true
    tickHookFnAddr = currentTickFnAddr()
    return true
end

-- 由后台定时器每隔 1 秒在游戏线程里检查一次：
--   1) 还没挂上 -> 重试注册（蓝图加载后即可成功）
--   2) 已挂上但蓝图函数对象地址变了（切图/重建蓝图）-> 用新 epoch 重新挂载
local nextHookCheck = 0
local function hookWatchdog()
    local now = os.clock()
    if now < nextHookCheck then return end
    nextHookCheck = now + 1.0

    if not tickHookInstalled then
        local ok, err = installTickHook()
        if ok then
            print(TAG .. " tick hook registered (" .. TICK_PATH .. ")")
        elseif now - lastHookFailLog >= 5 then
            lastHookFailLog = now
            print(TAG .. " tick hook not ready, retrying: " .. tostring(err))
        end
        return
    end

    local addr = currentTickFnAddr()
    if addr and tickHookFnAddr and addr ~= tickHookFnAddr then
        print(TAG .. " tick function changed, re-hooking")
        local ok, err = installTickHook()
        if not ok then
            print(TAG .. " re-hook failed: " .. tostring(err))
            tickHookInstalled = false
        end
    end
end

if type(RegisterHook) ~= "function" then
    print(TAG .. " RegisterHook missing; mod cannot run")
else
    -- 先尝试一次；失败也没关系，下面的定时器会继续重试
    local ok = installTickHook()
    if ok then
        print(TAG .. " tick hook registered (" .. TICK_PATH .. ")")
    else
        lastHookFailLog = os.clock()
        print(TAG .. " tick hook deferred until BasePlayer blueprint is loaded")
    end

    if type(LoopAsync) == "function" then
        LoopAsync(1000, function()
            if type(ExecuteInGameThread) == "function" then
                ExecuteInGameThread(function() pcall(hookWatchdog) end)
            else
                pcall(hookWatchdog)
            end
            return false -- 持续运行
        end)
    else
        print(TAG .. " LoopAsync missing; tick hook can only be installed at load time")
    end
end

-- ============================================================================
-- hub 联动：心跳检测 / 自动启动 / F5 打开游戏内管理器 / F6 显隐 HUD
-- ============================================================================
local hubAliveLogged = nil

local function hubAlive()
    local path = Config.HUB_HEARTBEAT_FILE
    if not path or path == "" then
        -- 兼容旧版 config.lua（没有 HUB_HEARTBEAT_FILE 字段）
        path = (os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp") .. "\\RON-DG_hub.hb"
    end
    local f = io.open(path, "r")
    if not f then return false end
    local line = f:read("*l")
    f:close()
    local ts = tonumber(line)
    if not ts then return false end
    return (os.time() - ts) >= 0 and (os.time() - ts) <= 6
end

local function spawnHub()
    if Config.AUTO_START_HUB == false then
        print(TAG .. " hub autostart disabled by config")
        return false
    end
    local bat = modRoot and (modRoot .. "start_auto.bat") or nil
    if not bat or bat == "" then
        print(TAG .. " hub autostart skipped: mod path unknown")
        return false
    end
    local probe = io.open(bat, "r")
    if not probe then
        print(TAG .. " hub autostart skipped: start_auto.bat not found in " .. tostring(modRoot))
        return false
    end
    probe:close()
    local ok, ret = pcall(os.execute, '"' .. bat .. '"')
    print(TAG .. " hub autostart: " .. tostring(ok and ret or ret))
    return ok
end

-- 关闭输出与恢复
local function doEstop()
    estop = true
    resetOutput()
    writeState(lastHp, 0)
    print(TAG .. " EMERGENCY STOP (intensity=0)")
end

local function doResume()
    resetOutput()
    healthProp = nil  -- 下一个样本只建立血量基线，不补算停机期间的掉血。
    estop = false
    lastSampleTime = 0
    writeState(lastHp, 0)
    print(TAG .. " resume requested")
end

local function switchWave(step)
    syncModConfig()
    if #waveNames == 0 then
        print(TAG .. " no waves available")
        return
    end
    local idx = 1
    for i, n in ipairs(waveNames) do
        if n == currentWave then idx = i break end
    end
    idx = ((idx - 1 + step) % #waveNames) + 1
    currentWave = waveNames[idx]
    print(TAG .. " wave -> " .. currentWave .. " (" .. idx .. "/" .. #waveNames .. ")")
    writeState(lastHp, 0)
end

local gameUI
if type(ExecuteInGameThread)=='function' and type(LoopAsync)=='function' then
    local ok,mod=pcall(dofile,scriptDir..'GameUI.lua')
    if ok then
        local started,err=pcall(mod.start,modRoot,function(off)
            if off then doEstop() else doResume() end
            mod.output(off)
        end)
        if started then gameUI=mod else print(TAG..' UI start: '..tostring(err)) end
    else print(TAG..' UI load: '..tostring(mod)) end
end

local function openMenu()
    if not gameUI then return end
    gameUI.toggle()
    if not hubAlive() then spawnHub() end
end

local function toggleHud()
    if gameUI then gameUI.hud() end
end

local function onHotkey(name)
    if name == hotkeys.estop then
        doEstop()
        if gameUI then gameUI.output(true) end
    elseif name == hotkeys.resume then
        doResume()
        if gameUI then gameUI.output(false) end
    elseif name == hotkeys.wave_next then
        switchWave(1)
    elseif name == hotkeys.wave_prev then
        switchWave(-1)
    elseif name == hotkeys.toggle_hud then
        toggleHud()
    elseif name == hotkeys.open_menu then
        openMenu()
    end
end

-- 按需注册按键绑定：只注册当前用到的键；游戏内改键后新键在热同步时补注册。
-- 回调按「键名」分发，再由 onHotkey 对照最新 hotkeys 映射执行，改键无需重启游戏。
local registeredKeys = {}
registerHotkeyKey = function(keyName)
    if registeredKeys[keyName] then return true end
    if not (RegisterKeyBind and Key) then return false end
    local k = Key[keyName]
    if k == nil then
        print(TAG .. " hotkey key unavailable in UE4SS Key table: " .. tostring(keyName))
        return false
    end
    local ok = pcall(RegisterKeyBind, k, function() onHotkey(keyName) end)
    if ok then
        registeredKeys[keyName] = true
        return true
    end
    print(TAG .. " hotkey register failed: " .. tostring(keyName))
    return false
end
for _, action in ipairs({"open_menu", "toggle_hud", "estop", "resume", "wave_next", "wave_prev"}) do
    registerHotkeyKey(hotkeys[action])
end

print(TAG .. " loaded. max=" .. tostring(Config.MAX_INTENSITY)
    .. "% keys: menu=" .. tostring(hotkeys.open_menu)
    .. " hud=" .. tostring(hotkeys.toggle_hud)
    .. " estop=" .. tostring(hotkeys.estop)
    .. " resume=" .. tostring(hotkeys.resume)
    .. " state=" .. tostring(Config.STATE_FILE))
writeState(nil, 0)

-- 游戏启动时自动在后台拉起 hub（设备桥接 + 原生 UMG 数据）；
-- 之后按 F5 才打开游戏内管理器。hub 若已在运行（心跳新鲜）则跳过。
if Config.AUTO_START_HUB ~= false then
    hubAliveLogged = hubAlive()
    if hubAliveLogged then
        print(TAG .. " hub already running (heartbeat fresh)")
    else
        spawnHub()
    end
end
