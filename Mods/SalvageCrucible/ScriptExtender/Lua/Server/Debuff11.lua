-- 幽灵缠身（#11）：战斗中每个自己回合开始 15% 目盲 1 回合（魔法黑暗）。
--
-- 触发链：
--   A* SCR_DB_11_C（仅战斗中由 SC.Debuffs.SyncCombat 挂）带 TickType StartTurn，
--   每个「自己回合」开始执行 TickFunctors "ApplyStatus(SCR_DB_11_TICK,100,1)"；
--   本文件监听 StatusApplied，收到隐藏标记后掷 15%，命中则施加原版
--   BLINDED_DARKNESS 6 秒（BG3 一回合 = 6 秒）。
--
-- 为什么用 BLINDED_DARKNESS 而不是 BLINDED：原版 DevilsSight 被动的 Boosts
-- 带 StatusImmunity(BLINDED_DARKNESS)，普通黑暗视觉没有这条免疫，正好对应
-- 设计「魔法黑暗：黑暗视觉无效，魔鬼视界可规避」。Lua 侧的 HasPassive 预检
-- 只用于跳过和日志，真正的兜底是引擎原生免疫。
SC = SC or {}
SC.Debuff11 = SC.Debuff11 or {}

local DEBUFF_ID = "SCR_DB_11"
local A_PASSIVE = "SCR_PB_DB_11"
local A_STATUS = "SCR_DB_11_C"
local TICK = "SCR_DB_11_TICK"
local BLIND = "BLINDED_DARKNESS"
local DEFAULT_CHANCE = 0.15
local BLIND_SECONDS = 6      -- 1 回合 = 6 秒
local COOLDOWN_MS = 4000     -- 同一角色 4 秒内不重复处理标记

local lastFire = {}   -- guid -> Ext.Timer.MonotonicTime() 毫秒
local warned = {}

local function log(s)
    SC.Log("debuff11: " .. tostring(s))
    SC.SaveLog()
end

local function shortGuid(guid)
    return tostring(guid or "?"):sub(1, 8)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

-- ApplyStatus/RemoveStatus 帧末生效：两个查询接口都试一次，避免同帧读不到。
local function hasStatus(guid, id)
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and tonumber(v) == 1 then return true end
    ok, v = pcall(Osi.HasAppliedStatus, guid, id)
    return ok and tonumber(v) == 1
end

local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    return ok and tonumber(v) == 1
end

local function nowMs()
    local t = 0
    pcall(function() t = tonumber(Ext.Timer.MonotonicTime()) or 0 end)
    return t
end

local function debuffDef()
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id == DEBUFF_ID then return d end
    end
    return nil
end

-- 拥有判定优先用 SC.Debuffs.Owns（与每日上限/不可重复同源）；
-- 兜底直接查 A 被动，避免 SC.DEBUFFS 还没补 passive 字段时整套失效。
local function ownsDebuff(guid, d)
    if type(SC.Debuffs) == "table" and SC.Debuffs.Owns then
        local ok, v = pcall(SC.Debuffs.Owns, guid, d)
        if ok and v then return true end
    end
    return hasPassive(guid, A_PASSIVE)
end

-- 概率按设计固定 0.15
local function effectChance()
    return DEFAULT_CHANCE
end

local function onTick(obj, status)
    if type(status) ~= "string" or status ~= TICK then return end
    local guid = SC.NormCharId(obj)
    if not guid then
        log("tick marker on non-character " .. tostring(obj))
        return
    end
    -- 标记只用于通知，收到就立刻撤掉（即使后面提前 return 也不留残留）。
    pcall(Osi.RemoveStatus, guid, TICK)

    local d = debuffDef()
    if not d then
        if not warned.noDef then
            warned.noDef = true
            log("SC.DEBUFFS missing #11 entry, ignored")
        end
        return
    end
    if not ownsDebuff(guid, d) then
        log("skip not-owned guid=" .. shortGuid(guid))
        return
    end
    if not inCombat(guid) then
        log("skip not-in-combat guid=" .. shortGuid(guid))
        return
    end
    if not hasStatus(guid, A_STATUS) then
        log("skip no A* guid=" .. shortGuid(guid))
        return
    end

    -- 冷却只作兜底：时间源不可用时（now<=0）不启用，避免一次后就永久锁死。
    local now = nowMs()
    if now > 0 and lastFire[guid] and (now - lastFire[guid]) < COOLDOWN_MS then
        log(string.format("skip cooldown guid=%s dt=%.0fms", shortGuid(guid), now - lastFire[guid]))
        return
    end
    if now > 0 then lastFire[guid] = now end

    local chance = effectChance()
    local roll = math.random()
    if roll >= chance then
        log(string.format("roll=%.3f chance=%.2f miss guid=%s", roll, chance, shortGuid(guid)))
        return
    end

    if hasPassive(guid, "DevilsSight") then
        log(string.format("roll=%.3f chance=%.2f skip devils-sight guid=%s",
            roll, chance, shortGuid(guid)))
        return
    end
    if hasStatus(guid, "BLINDED") or hasStatus(guid, BLIND) then
        log(string.format("roll=%.3f chance=%.2f skip already-blind guid=%s",
            roll, chance, shortGuid(guid)))
        return
    end

    local ok, err = pcall(Osi.ApplyStatus, guid, BLIND, BLIND_SECONDS)
    log(string.format("roll=%.3f chance=%.2f blind=%s guid=%s ok=%s%s",
        roll, chance, BLIND, shortGuid(guid), tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
    if ok then
        Ext.Timer.WaitFor(400, function()
            local okT, turns = pcall(Osi.GetStatusTurns, guid, BLIND)
            log("duration " .. BLIND .. " turns=" .. tostring(okT and turns or "?"))
        end)
    end
end

function SC.Debuff11.Install()
    if SC.Debuff11.installed then return end
    SC.Debuff11.installed = true
    local ok, err = pcall(function()
        Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(obj, status)
            local ok2, err2 = pcall(onTick, obj, status)
            if not ok2 then log("handler error " .. tostring(err2)) end
        end)
    end)
    log("install StatusApplied ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
end

return SC.Debuff11
