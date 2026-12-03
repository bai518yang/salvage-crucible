-- MCM 消耗品子池开关（设计 §5.2 / §10.1）
--
-- 设计：Mystra's Scrolls / Expansion 两个 mod 消耗品子池由 MCM 开关控制、默认关闭；
-- 5eSpells 子池当前无条目，只保留开关位。开关开启且对应 mod 在载入顺序里时，
-- 其条目才并入「消耗品抽取 / 熔炉馈赠」的同一稀有度桶（不另给独立概率）。
--
-- MCM 是可选依赖（meta.lsx 不再硬依赖）：
--   * 读值降级链：本 mod 环境里的 MCM（MCM 注入到 Mods[ModTable]）
--     → Mods[SC.MOD_TABLE].MCM → Mods.BG3MCM.Get(id, SC.MOD_UUID) → nil
--   * nil / false / 调用失败 一律视为「关闭」，不报错、不缓存（每次抽卡现读，
--     客户端在 MCM 面板切换后服务器端下一次抽卡即生效）。
--
-- 日志：每次 GetList 只打一行 `modpool: mystra=… exp=… 5e=… n=…`
--       （值 = on / off / nil(读不到) / missing-mod(开关开但 mod 未载入)）。
SC = SC or {}
SC.ModConsumables = SC.ModConsumables or {}

-- src（Pools.modConsumables 里的字段）-> MCM 设置 ID + 对应 mod UUID
local SWITCH = {
    mys = {
        setting = "sc_mod_mystra",
        mod = "1c1568b8-8a77-e4fe-5402-fb1dc1360b20",
    },
    exp = {
        setting = "sc_mod_expansion",
        mod = "a2c4b0fc-e745-41df-81b7-fa53950d86a0",
    },
}

-- 从 MCM 读一个设置值。返回 true/false/nil（nil = MCM 不可用或设置缺失）。
local function mcmGet(settingId)
    -- 1) 本 mod 全局环境里的 MCM（MCM 会把 API 注入 Mods[ModTable]，也就是本 mod 的 _ENV）
    local ok1, v1 = pcall(function()
        if type(MCM) == "table" and type(MCM.Get) == "function" then
            return MCM.Get(settingId)
        end
    end)
    if ok1 and v1 ~= nil then return v1 end

    -- 2) 显式取本 mod 表上的 MCM（防止环境注入晚于本文件加载）
    local ok2, v2 = pcall(function()
        local t = Mods and Mods[SC.MOD_TABLE]
        if t and type(t.MCM) == "table" and type(t.MCM.Get) == "function" then
            return t.MCM.Get(settingId)
        end
    end)
    if ok2 and v2 ~= nil then return v2 end

    -- 3) MCM 对外暴露在 Mods.BG3MCM 的公开方法（显式传本 mod UUID）
    local ok3, v3 = pcall(function()
        local m = Mods and Mods.BG3MCM
        if m and type(m.Get) == "function" then
            return m.Get(settingId, SC.MOD_UUID)
        end
    end)
    if ok3 then return v3 end

    return nil
end

-- on / off / nil / missing-mod
local function stateOf(src)
    local sw = SWITCH[src]
    if not sw then return "nil" end

    local v = mcmGet(sw.setting)
    if v ~= true then
        return (v == false) and "off" or "nil"
    end

    local okM, loaded = pcall(Ext.Mod.IsModLoaded, sw.mod)
    if not (okM and loaded == true) then return "missing-mod" end
    return "on"
end

--- 该 mod 子池是否启用（开关开 + 对应 mod 已载入）
---@param src string "mys" / "exp" / "5e"
---@return boolean
function SC.ModConsumables.IsEnabled(src)
    return stateOf(src) == "on"
end

--- 已启用 mod 子池的全部条目（Pools.modConsumables 中按 src 过滤）
--- 每次抽卡调用一次即可；不缓存，保证 MCM 切换后即时生效。
---@return table[] entries
function SC.ModConsumables.List()
    local states, enabled = {}, {}
    for src in pairs(SWITCH) do
        local st = stateOf(src)
        states[src] = st
        if st == "on" then enabled[src] = true end
    end

    local out = {}
    for _, e in ipairs((SC.Pools and SC.Pools.modConsumables) or {}) do
        if enabled[e.src] then out[#out + 1] = e end
    end

    SC.Log(string.format("modpool: mystra=%s exp=%s n=%d",
        states.mys or "nil", states.exp or "nil", #out))
    SC.SaveLog()
    return out
end

return SC.ModConsumables
