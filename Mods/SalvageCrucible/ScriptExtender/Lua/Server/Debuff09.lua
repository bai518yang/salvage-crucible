-- 灵魂燃烧（#9，设计 v3.2 §6.4 #9，2026-12-02 口径）
--
-- 每回合开始掷 50%：
--   * 命中 → 再 50/50：额外动作（ACT）或额外附赠动作（BON），并挂 2 回合减益
--     BURN（AC -1、伤害 -1D4；效果不叠，重复触发只刷新为 2 回合、不累加）；
--     BURN 的 EndTurn tick 额外造成 1D10 心灵伤害（触发当回合末一次，
--     下回合末再一次）。
--   * 未中 → 立刻受 3D8 心灵伤害（原生伤害载体 HIT3D8）。
--
-- 触发链沿用 #11：A* SCR_DB_09_C 的 TickType StartTurn + TickFunctors 挂隐藏标记
-- SCR_DB_09_TICK，本文件监听 StatusApplied；只在该角色自己的回合、且 A* 存在时生效。
--
-- 额外动作/附赠走原版资源 Boost（ACTION_SURGE / WHOLENESS_OF_BODY 同款），
-- 因此可和 Haste / Action Surge 叠加（设计允许）。
SC = SC or {}
SC.Debuff09 = SC.Debuff09 or {}

local DEBUFF_ID = "SCR_DB_09"
local A_PASSIVE = "SCR_PB_DB_09"
local A_STATUS = "SCR_DB_09_C"
local TICK = "SCR_DB_09_TICK"
local BURN = "SCR_DB_09_BURN"
local ACT = "SCR_DB_09_ACT"
local BON = "SCR_DB_09_BON"
local HIT3D8 = "SCR_DB_09_HIT3D8"

local DEFAULT_CHANCE = 0.5
local BURN_SECONDS = 12        -- 2 回合 = 12 秒
local RESOURCE_SECONDS = 6     -- 1 回合
local COOLDOWN_MS = 4000

local lastFire = {}            -- guid -> MonotonicTime 毫秒
local warned = {}

local function log(s)
    SC.Log("debuff09: " .. tostring(s))
    SC.SaveLog()
end

local function warnOnce(key, s)
    if warned[key] then return end
    warned[key] = true
    log(s)
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return string.sub(tostring(v), 1, 8)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

-- ApplyStatus/RemoveStatus 帧末生效：两个查询接口都试一次。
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

local function statsDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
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

-- 拥有判定优先 SC.Debuffs.Owns；兜底直接查 A 被动（SC.DEBUFFS 还没补
-- passive 字段时也能工作）。
local function ownsDebuff(guid, d)
    if type(SC.Debuffs) == "table" and SC.Debuffs.Owns then
        local ok, v = pcall(SC.Debuffs.Owns, guid, d)
        if ok and v then return true end
    end
    return hasPassive(guid, A_PASSIVE)
end

local function effectChance() return DEFAULT_CHANCE end

-- BURN 当前剩余回合：仅用于日志（was_turns），不参与时长计算。
local function burnRemainingTurns(guid)
    if not hasStatus(guid, BURN) then return 0 end
    local ok, turns = pcall(Osi.GetStatusTurns, guid, BURN)
    if ok then
        local t = tonumber(turns)
        if t and t > 0 then return t end
    end
    local ok2, life = pcall(Osi.GetStatusCurrentLifetime, guid, BURN)
    if ok2 then
        local l = tonumber(life)
        if l and l > 0 then
            return math.max(1, math.floor(l / 6 + 0.5))
        end
    end
    return 1
end

-- 挂 ACT/BON：已经存在就跳过（状态在 = Boost 在，本回合已经有这份资源；
-- 再 apply 可能叠加成 2 点，宁可不给也不双给）。不存在才新挂 6 秒。
local function grantResource(guid, id, label)
    if not statsDefined(id) then
        warnOnce("missing|" .. id, "missing stats " .. id .. " (skipped)")
        return false
    end
    if hasStatus(guid, id) then
        log(string.format("resource=%s label=%s guid=%s already-active skip",
            id, label, shortGuid(guid)))
        return true
    end
    local ok, err = pcall(Osi.ApplyStatus, guid, id, RESOURCE_SECONDS)
    log(string.format("resource=%s label=%s guid=%s ok=%s%s",
        id, label, shortGuid(guid), tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
    return ok
end

-- 挂/刷新 BURN：每次固定 2 回合（12 秒），刷新而不是累加时长。
local function applyBurn(guid)
    if not statsDefined(BURN) then
        warnOnce("missing|" .. BURN, "missing stats " .. BURN .. " (skipped)")
        return false
    end
    local wasTurns = burnRemainingTurns(guid)   -- 只用于日志
    local ok, err = pcall(Osi.ApplyStatus, guid, BURN, BURN_SECONDS)
    log(string.format("burn guid=%s was_turns=%d refresh_sec=%d ok=%s%s",
        shortGuid(guid), wasTurns, BURN_SECONDS, tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
    return ok
end

local function hit3d8(guid, roll, chance)
    if not statsDefined(HIT3D8) then
        warnOnce("missing|" .. HIT3D8, "missing stats " .. HIT3D8 .. " (skipped)")
        return
    end
    local ok, err = pcall(Osi.ApplyStatus, guid, HIT3D8, 1, 1, guid)
    log(string.format("roll=%.3f chance=%.2f branch=hit3d8 guid=%s carrier=%s ok=%s%s",
        roll, chance, shortGuid(guid), HIT3D8, tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
end

local function onTick(obj, status)
    if type(status) ~= "string" or status ~= TICK then return end
    local guid = SC.NormCharId(obj)
    if not guid then
        log("tick marker on non-character " .. tostring(obj))
        return
    end
    -- 标记只用于通知，先撤掉，避免残留。
    pcall(Osi.RemoveStatus, guid, TICK)

    local d = debuffDef()
    if not d then
        warnOnce("nodef", "SC.DEBUFFS missing #9 entry, ignored")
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

    local now = nowMs()
    if now > 0 and lastFire[guid] and (now - lastFire[guid]) < COOLDOWN_MS then
        log(string.format("skip cooldown guid=%s dt=%.0fms",
            shortGuid(guid), now - lastFire[guid]))
        return
    end
    if now > 0 then lastFire[guid] = now end

    local chance = effectChance()
    local roll = math.random()
    if roll >= chance then
        hit3d8(guid, roll, chance)
        return
    end

    local branch = (math.random() < 0.5) and "action" or "bonus"
    if branch == "action" then
        grantResource(guid, ACT, branch)
    else
        grantResource(guid, BON, branch)
    end
    applyBurn(guid)
end

-- 脱战清理：BURN/ACT/BON（以及可能残留的标记）。
local function onLeftCombat(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    local removed = {}
    for _, id in ipairs({ BURN, ACT, BON, TICK }) do
        if hasStatus(guid, id) then
            pcall(Osi.RemoveStatus, guid, id)
            removed[#removed + 1] = id
        end
    end
    if #removed > 0 then
        log("left combat cleanup " .. table.concat(removed, ",")
            .. " guid=" .. shortGuid(guid))
    end
end

function SC.Debuff09.Install()
    if SC.Debuff09.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff09.installed = true

    local okApply, errApply = pcall(function()
        Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(obj, status)
            local ok, err = pcall(onTick, obj, status)
            if not ok then log("StatusApplied handler error " .. tostring(err)) end
        end)
    end)

    local okLeft, errLeft = pcall(function()
        Ext.Osiris.RegisterListener("LeftCombat", 2, "after", function(obj)
            local ok, err = pcall(onLeftCombat, obj)
            if not ok then log("LeftCombat handler error " .. tostring(err)) end
        end)
    end)

    log("install StatusApplied/4 ok=" .. tostring(okApply)
        .. (okApply and "" or (" err=" .. tostring(errApply)))
        .. " LeftCombat/2 ok=" .. tostring(okLeft)
        .. (okLeft and "" or (" err=" .. tostring(errLeft))))

    if not (okApply and okLeft) then SC.Debuff09.installed = false end
end

return SC.Debuff09
