-- 元素失控（#16）
--
-- 设计 v3.2 §6.4 #16：全天；每次使用法术受该法术对应属性 1D6 伤害；
-- 无伤害类型的法术不触发。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_16（SC_Debuff_16.txt，PassiveData + Highlighted，
--     无 Boosts，只做显示）；无 A*、无元素变体。
--   * 监听 CastedSpell(5)（成功施放才发；被反制/失败走 CastSpellFailed）。
--   * CastedSpell 第 4 参是「法术学派」（探针实测：火焰箭 = Evocation、
--     寒冰之触 = Necromancy、光亮术 = Evocation），不是伤害类型，不能当元素用。
--   * 伤害类型从 stats 推：TooltipDamageList → SpellSuccess → SpellFail →
--     SpellProperties，取第一条 DealDamage(..., <Type>)；卷轴/法杖/物品法术是
--     _FromScroll/_FromItem/_FromWand/_FromWeapon 变体，取不到时回退到父条目。
--   * 伤害走原生载体状态（SC_Debuff_16.txt 里的 SCR_DB_16_HIT_<TYPE>）：
--     Osi.ApplyStatus(caster, carrier, 1, 1, caster)；载体的 OnApplyFunctors 是
--     DealDamage(1d6,<Type>,Magical)，由引擎掷 1d6 并按元素结算（不再用
--     Osi.ApplyDamage 直扣整数；载体伤害的战斗记录仍无来源名，已知限制）。
--   * 去重：storyActionId|caster；storyActionId 为 0/缺失时按 caster 用 300ms 窗口。
--   * 投掷（SpellType == "Throw"）是否算“使用法术”设计未定：本版只记日志观察，
--     不擅自排除；SCR_ 开头的自有测试/天赋法术直接跳过。
SC = SC or {}
SC.Debuff16 = SC.Debuff16 or {}

local PASSIVE = "SCR_PB_DB_16"
local CARRIER_PREFIX = "SCR_DB_16_HIT_"

-- 与 Hunter.lua 的 DAMAGE_TYPES 一致（13 种 DamageType）。
local DAMAGE_TYPES = {
    Acid = true, Bludgeoning = true, Cold = true, Fire = true, Force = true,
    Lightning = true, Necrotic = true, Piercing = true, Poison = true,
    Psychic = true, Radiant = true, Slashing = true, Thunder = true,
}

-- 按优先级读取的 stats 字段（TooltipDamageList 是该法术的“主伤害类型”）。
local FIELDS = { "TooltipDamageList", "SpellSuccess", "SpellFail", "SpellProperties" }
local SUFFIXES = { "_FromScroll", "_FromItem", "_FromWand", "_FromWeapon" }

local dtypeCache = {}   -- spell 名 -> dtype | false（查过但没有）
local missingCarrier = {} -- carrier 名 -> true（stats 里不存在，只记一次）
local seenCast = {}     -- "storyActionId|caster" -> true
local seenCount = 0
local recentCast = {}   -- caster -> true（storyActionId 为 0 时的 300ms 窗口）

local function log(msg)
    SC.Log("debuff16: " .. tostring(msg))
    SC.SaveLog()
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return tostring(v)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

-- 伤害类型 -> 隐藏载体状态名（SCR_DB_16_HIT_<TYPE>）。
local function carrierOf(dtype)
    return CARRIER_PREFIX .. string.upper(dtype)
end

-- 载体状态是否真的注册进了 stats（缺失时只打一次日志再跳过）。
local function carrierDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

-- 一条 functor 文本里所有合法 DealDamage 伤害类型（保持出现顺序，去重）。
local function typesIn(text)
    local out, seen = {}, {}
    if type(text) ~= "string" or text == "" then return out end
    for dtype in text:gmatch("DealDamage%(%s*[^,]*,%s*([%a]+)") do
        if DAMAGE_TYPES[dtype] and not seen[dtype] then
            seen[dtype] = true
            out[#out + 1] = dtype
        end
    end
    return out
end

-- 读一个可选的 stats 字符串字段；字段不存在/为空/为 "nil" 时返回 nil。
-- 用 tostring 兜底：个别 stats 字段可能是 FixedString 之类的 userdata。
local function fieldOf(st, key)
    local ok, v = pcall(function() return st[key] end)
    if not ok or v == nil then return nil end
    local s = tostring(v)
    if s ~= "" and s ~= "nil" then return s end
    return nil
end

-- 查一条 stats：返回 (第一个合法 dtype, 该字段里的全部 dtype 列表)。
local function lookup(spell)
    local ok, st = pcall(Ext.Stats.Get, spell)
    if not ok or not st then return nil, nil end
    for _, key in ipairs(FIELDS) do
        local list = typesIn(fieldOf(st, key))
        if #list > 0 then return list[1], list end
    end
    return nil, nil
end

-- _FromScroll / _FromItem / _FromWand / _FromWeapon -> 父条目名；无后缀返回 nil。
local function parentOf(spell)
    for _, suffix in ipairs(SUFFIXES) do
        local n = #suffix
        if #spell > n and string.sub(spell, -n) == suffix then
            return string.sub(spell, 1, #spell - n)
        end
    end
    return nil
end

-- 法术 -> 伤害类型（带缓存；多类型取第一条并记日志）。
local function damageTypeOf(spell)
    local cached = dtypeCache[spell]
    if cached ~= nil then
        if cached == false then return nil end
        return cached
    end
    local dtype, all = lookup(spell)
    if not dtype then
        local parent = parentOf(spell)
        if parent then
            dtype, all = lookup(parent)
            if dtype then dtypeCache[parent] = dtype end
        end
    end
    if not dtype then
        dtypeCache[spell] = false
        return nil
    end
    dtypeCache[spell] = dtype
    if all and #all > 1 then
        log("multi-type spell=" .. tostring(spell)
            .. " types=" .. table.concat(all, ",")
            .. " -> " .. tostring(dtype))
    end
    return dtype
end

local function onCastedSpell(caster, spell, spellType, spellField, storyActionId)
    if SC.Debuff16.applying then return end
    local guid = SC.NormCharId(caster)
    if not guid then return end
    if not hasPassive(guid, PASSIVE) then return end
    if spell == nil then return end
    spell = tostring(spell)
    if spell == "" or spell == "nil" then return end
    if string.sub(spell, 1, 4) == "SCR_" then return end

    local okC, isChar = pcall(Osi.IsCharacter, guid)
    if not (okC and tonumber(isChar) == 1) then return end

    -- 去重：优先 storyActionId（每次施放唯一）；0/缺失时用 300ms 窗口。
    local sid = tonumber(storyActionId) or 0
    if sid ~= 0 then
        local key = tostring(sid) .. "|" .. guid
        if seenCast[key] then
            log("dup cast spell=" .. spell .. " sid=" .. tostring(sid))
            return
        end
        seenCast[key] = true
        seenCount = seenCount + 1
        if seenCount > 400 then
            seenCast = {}
            seenCount = 0
        end
    else
        if recentCast[guid] then
            log("dup cast (300ms window) spell=" .. spell)
            return
        end
        recentCast[guid] = true
        Ext.Timer.WaitFor(300, function() recentCast[guid] = nil end)
    end

    local dtype = damageTypeOf(spell)
    if not dtype then
        log("skip no damage type spell=" .. spell
            .. " spellType=" .. tostring(spellType)
            .. " field=" .. tostring(spellField))
        return
    end

    -- 设计未定：投掷是否算“使用法术”。先只观察，照常结算，不擅自排除。
    if tostring(spellType) == "Throw" then
        log("observe throw spell=" .. spell .. " dtype=" .. tostring(dtype))
    end

    -- 用隐藏载体状态走引擎伤害管线：DealDamage(1d6,<Type>,Magical) 由引擎掷骰。
    local carrier = carrierOf(dtype)
    if not carrierDefined(carrier) then
        if not missingCarrier[carrier] then
            missingCarrier[carrier] = true
            log("missing carrier " .. carrier .. " dtype=" .. tostring(dtype))
        end
        return
    end

    SC.Debuff16.applying = true
    local okA, errA = pcall(Osi.ApplyStatus, guid, carrier, 1, 1, guid)
    SC.Debuff16.applying = false
    log("cast spell=" .. spell
        .. " spellType=" .. tostring(spellType)
        .. " dtype=" .. tostring(dtype)
        .. " carrier=" .. carrier
        .. " sid=" .. tostring(storyActionId)
        .. " caster=" .. shortGuid(guid)
        .. " ok=" .. tostring(okA)
        .. (okA and "" or (" err=" .. tostring(errA))))
end

function SC.Debuff16.Install()
    if SC.Debuff16.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff16.installed = true
    local ok, err = pcall(function()
        Ext.Osiris.RegisterListener("CastedSpell", 5, "after", onCastedSpell)
    end)
    log("install CastedSpell/5 ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    if not ok then SC.Debuff16.installed = false end
end

-- 控制台/探针可直接查某个法术会取到什么伤害类型/载体。
SC.Debuff16.DamageTypeOf = damageTypeOf
SC.Debuff16.CarrierOf = carrierOf

return SC.Debuff16
