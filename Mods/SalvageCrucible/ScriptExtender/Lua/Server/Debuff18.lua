-- 孤独恐惧（#18，设计 v3.2 §6.4）
--
-- 设计原文：任何地点均判定：拥有此 debuff 且 12m 内无队伍成员 →
--   每回合 1D4 心灵伤害、攻击掷骰 -1；独狼不受伤 ｜ 类型：全天
-- 已确认口径：
--   * 独狼 = 完全无效果（不挂 ISO、不结算伤害）；
--   * 周期：战斗中每回合 / 战斗外每 6 秒（§6.1）；
--   * 手动非战斗回合制按“回合”结算，不按 6 秒；
--   * 死亡不算陪伴、倒地算（只判 IsDead，不判 DOWNED）；
--   * 名称「孤独恐惧」（0034）。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_18（无 Boosts，只显示）；无 A*（全天类）。
--   * 孤立时挂隐藏状态 SCR_DB_18_ISO（RollBonus(Attack,-1)，flags 全隐藏）。
--     30 秒时长；轮询发现状态缺失且仍在孤立时补挂（脚本停摆最多残留 30 秒）。
--   * 战斗内 / 手动回合制：TurnStarted(1) 实时算距离，孤立则挂原生载体
--     SCR_DB_18_HIT（OnApplyFunctors DealDamage(1d4,Psychic,Magical)，1 秒）。
--   * 普通探索：仅在“非战斗 + 非回合制”时用轮询累计 6 秒；
--     回合制状态优先查 Osi.IsInForceTurnBasedMode，查询不可用时用
--     EnteredForceTurnBased/LeftForceTurnBased 事件兜底。
--   * 距离：Osi.GetDistanceTo（三维、米）；<= 12m 算「有人陪伴」。
--     读取失败 / 跨等级 / 死亡（IsDead=1）一律按「远」处理。
--   * 独狼：#SC.PartyMembers() <= 1 或 Osi.IsOnlyPlayerInParty(guid)==1。
--   * 轮询：有拥有者 1000ms；无人拥有 3000ms 空转只查 HasPassive。
--   * 长休：SC.Debuffs.Clear 通过 SC.DEBUFFS 条目的 aux 列表清 ISO/HIT（root 接线）。
SC = SC or {}
SC.Debuff18 = SC.Debuff18 or {}

local DEBUFF_ID = "SCR_DB_18"
local A_PASSIVE = "SCR_PB_DB_18"
local ISO = "SCR_DB_18_ISO"
local HIT = "SCR_DB_18_HIT"

local RANGE = 12.0
local POLL_ACTIVE = 1000
local POLL_IDLE = 3000
local ISO_SECONDS = 30
local ISO_REFRESH_MS = 2500
local TICK_MS = 6000
local HIT_GUARD_MS = 1000

local state = SC.Debuff18.state or {}
SC.Debuff18.state = state
local warned = {}

local function log(msg)
    SC.Log("debuff18: " .. tostring(msg))
    pcall(SC.SaveLog)
end

local function warnOnce(key, msg)
    if warned[key] then return end
    warned[key] = true
    log(msg)
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return string.sub(tostring(v), 1, 12)
end

local function nowMs()
    local t = 0
    pcall(function() t = tonumber(Ext.Timer.MonotonicTime()) or 0 end)
    return t
end

local function newState()
    return { acc = 0, lastHit = 0, lastIsoAt = 0, solo = false, iso = false, hpZero = false }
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

local function isDead(guid)
    local ok, v = pcall(Osi.IsDead, guid)
    return ok and tonumber(v) == 1
end

-- 当前 HP；取不到时返回 nil。HP <= 0（倒地/死亡）后暂停 6 秒真伤。
local function hpOf(guid)
    local ok, v = pcall(Osi.GetHitpoints, guid)
    return ok and tonumber(v) or nil
end

-- 回合制模式（战斗内或手动“非战斗回合制”）。
-- 优先 Osi.IsInForceTurnBasedMode：1 参/0 参都 pcall 试，哪个不报错固定用哪个。
-- EnteredForceTurnBased / LeftForceTurnBased 事件仅作查询不可用时的兜底。
local tbQueryKind = nil   -- "arg1" | "arg0" | "none"
local tbGlobal = false

local function toBool(v)
    if type(v) == "boolean" then return v end
    return tonumber(v) == 1
end

local function tbQuery(guid)
    if tbQueryKind == nil then
        local ok1, v1 = pcall(Osi.IsInForceTurnBasedMode, guid)
        if ok1 and v1 ~= nil then
            tbQueryKind = "arg1"
            return toBool(v1), true
        end
        local ok0, v0 = pcall(Osi.IsInForceTurnBasedMode)
        if ok0 and v0 ~= nil then
            tbQueryKind = "arg0"
            return toBool(v0), true
        end
        tbQueryKind = "none"
        return false, false
    end
    if tbQueryKind == "arg1" then
        local ok, v = pcall(Osi.IsInForceTurnBasedMode, guid)
        if ok and v ~= nil then return toBool(v), true end
    elseif tbQueryKind == "arg0" then
        local ok, v = pcall(Osi.IsInForceTurnBasedMode)
        if ok and v ~= nil then return toBool(v), true end
    end
    return false, false
end

local function isTurnBased(guid)
    local v, ok = tbQuery(guid)
    if ok then return v end
    local s = state[guid]
    if s and s.tbEvent ~= nil then return s.tbEvent == true end
    return tbGlobal
end

local function statsDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

local function partyMembers()
    local ok, members = pcall(SC.PartyMembers)
    if ok and type(members) == "table" then return members end
    warnOnce("party", "PartyMembers failed: " .. tostring(members))
    return {}
end

-- 独狼：队伍列表只有自己，或引擎判定“队伍里只有这一名玩家”。
local function isSolo(members, guid)
    if #members <= 1 then return true, "party<=1" end
    local ok, v = pcall(Osi.IsOnlyPlayerInParty, guid)
    if ok and tonumber(v) == 1 then return true, "onlyPlayerInParty" end
    return false
end

-- 12m 内是否有活着的队伍成员；顺带返回最近成员与距离（仅日志用）。
-- 距离读取失败、负数、死亡成员一律不算“陪伴”。
local function isIsolated(guid, members)
    local nearest, nd = nil, nil
    for _, m in ipairs(members) do
        if m ~= guid and not isDead(m) then
            local ok, raw = pcall(Osi.GetDistanceTo, guid, m)
            local d = ok and tonumber(raw) or nil
            if d and d >= 0 then
                if not nd or d < nd then nearest, nd = m, d end
                if d <= RANGE then return false, m, d end
            end
        end
    end
    return true, nearest, nd
end

-- 挂/摘 ISO。挂的时候带 2.5 秒重试闸门，避免 ApplyStatus 帧末生效导致每个 tick 重挂。
local function setIso(guid, want, nearestD, why)
    local s = state[guid]
    if not s then return end
    if want then
        if not hasStatus(guid, ISO) then
            local now = nowMs()
            if now <= 0 or now - (s.lastIsoAt or 0) >= ISO_REFRESH_MS then
                local ok, err = pcall(Osi.ApplyStatus, guid, ISO, ISO_SECONDS)
                s.lastIsoAt = now
                log(string.format("iso on guid=%s d=%s why=%s ok=%s%s",
                    shortGuid(guid),
                    nearestD and string.format("%.2f", nearestD) or "nil",
                    tostring(why), tostring(ok),
                    ok and "" or (" err=" .. tostring(err))))
            end
        end
        s.iso = true
    else
        if hasStatus(guid, ISO) then
            local ok, err = pcall(Osi.RemoveStatus, guid, ISO)
            log("iso off guid=" .. shortGuid(guid) .. " why=" .. tostring(why)
                .. " ok=" .. tostring(ok)
                .. (ok and "" or (" err=" .. tostring(err))))
        end
        s.iso = false
        s.acc = 0
    end
end

local function hit(guid, why)
    if isDead(guid) then return end
    local s = state[guid]
    if not s then return end
    local hp = hpOf(guid)
    if hp and hp <= 0 then
        if not s.hpZero then
            s.hpZero = true
            log("hit paused hp<=0 guid=" .. shortGuid(guid))
        end
        return
    end
    s.hpZero = false
    local now = nowMs()
    if now > 0 and (s.lastHit or 0) > 0 and now - s.lastHit < HIT_GUARD_MS then
        return
    end
    if not statsDefined(HIT) then
        warnOnce("missing|" .. HIT, "missing stats " .. HIT)
        return
    end
    local ok, err = pcall(Osi.ApplyStatus, guid, HIT, 1, 1, guid)
    s.lastHit = now
    log(string.format("hit guid=%s why=%s ok=%s%s",
        shortGuid(guid), tostring(why), tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
end

local function updateOwner(guid, members, intervalMs)
    local s = state[guid]
    local fresh = false
    if not s then
        s = newState()
        state[guid] = s
        fresh = true
        log("owner guid=" .. shortGuid(guid))
    end

    if isDead(guid) then
        setIso(guid, false, nil, "dead")
        s.acc = 0
        return
    end

    local solo, why = isSolo(members, guid)
    if solo then
        if not s.solo then
            log("solo skip guid=" .. shortGuid(guid) .. " why=" .. tostring(why))
            s.solo = true
        end
        setIso(guid, false, nil, "solo")
        s.acc = 0
        return
    end
    if s.solo then
        log("solo end guid=" .. shortGuid(guid))
        s.solo = false
    end

    local iso, _, nd = isIsolated(guid, members)
    setIso(guid, iso, nd, "poll")

    local combat = inCombat(guid)
    local tb = isTurnBased(guid)
    if iso and not combat and not tb then
        if not fresh then s.acc = s.acc + intervalMs end
        if s.acc >= TICK_MS then
            s.acc = 0
            hit(guid, "timer")
        end
    else
        s.acc = 0
    end
end

local function updateAll(intervalMs)
    local members = partyMembers()
    local any = false
    local seen = {}
    for _, guid in ipairs(members) do
        if hasPassive(guid, A_PASSIVE) then
            any = true
            seen[guid] = true
            updateOwner(guid, members, intervalMs)
        elseif state[guid] then
            if hasStatus(guid, ISO) then
                pcall(Osi.RemoveStatus, guid, ISO)
                log("iso cleanup guid=" .. shortGuid(guid))
            end
            state[guid] = nil
        end
    end
    -- 离开队伍/实体消失的残留
    for guid in pairs(state) do
        if not seen[guid] then
            if hasStatus(guid, ISO) then
                pcall(Osi.RemoveStatus, guid, ISO)
                log("iso cleanup guid=" .. shortGuid(guid))
            end
            state[guid] = nil
        end
    end
    SC.Debuff18.anyOwner = any
end

local function onTurnStarted(obj)
    local guid = SC.NormCharId(obj)
    if not guid or not hasPassive(guid, A_PASSIVE) then return end
    if isDead(guid) then return end

    local s = state[guid]
    if not s then
        s = newState()
        state[guid] = s
    end

    local members = partyMembers()
    if isSolo(members, guid) then
        setIso(guid, false, nil, "solo")
        s.acc = 0
        return
    end

    local iso, _, nd = isIsolated(guid, members)
    setIso(guid, iso, nd, "turn")
    s.acc = 0
    if iso then
        hit(guid, "turn")
    end
end

-- 进/出战斗：重置 6 秒累计。进战斗时清掉 lastHit 冷却，
-- 避免“战斗外最后一次 tick + 本回合 TurnStarted”被 1 秒冷却吃掉本回合伤害。
local function onCombatBoundary(obj, why)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    local s = state[guid]
    if not s then return end
    s.acc = 0
    if why == "entered" then s.lastHit = 0 end
    log("combat " .. tostring(why) .. " guid=" .. shortGuid(guid))
end

-- 回合制事件兜底：事件只带一个 guid 时，其余队员靠全局标记。
local function onTbEvent(entered, ...)
    tbGlobal = entered
    local guid = SC.NormCharId(select(1, ...))
    if not guid then return end
    local s = state[guid]
    if not s then return end
    s.tbEvent = entered
    s.acc = 0
end

local function regTbEvent(name, entered)
    for _, arity in ipairs({ 1, 2 }) do
        local a = arity
        local ok = pcall(function()
            Ext.Osiris.RegisterListener(name, a, "after", function(...)
                pcall(onTbEvent, entered, ...)
            end)
        end)
        if ok then return true end
    end
    return false
end

local function loop(intervalMs)
    pcall(updateAll, intervalMs)
    local nextMs = SC.Debuff18.anyOwner and POLL_ACTIVE or POLL_IDLE
    pcall(Ext.Timer.WaitForRealtime, nextMs, function()
        loop(nextMs)
    end)
end

function SC.Debuff18.Install()
    if SC.Debuff18.installed then
        log("install skipped")
        return
    end
    SC.Debuff18.installed = true

    local function handlerError(name, err)
        warnOnce("handler|" .. name, name .. " handler error " .. tostring(err))
    end

    local function reg(name, arity, fn)
        local ok, err = pcall(function()
            Ext.Osiris.RegisterListener(name, arity, "after", fn)
        end)
        if not ok then
            log("install listener " .. name .. "/" .. tostring(arity)
                .. " failed: " .. tostring(err))
        end
        return ok
    end

    local okTurn = reg("TurnStarted", 1, function(obj)
        local ok, err = pcall(onTurnStarted, obj)
        if not ok then handlerError("TurnStarted", err) end
    end)
    local okEnter = reg("EnteredCombat", 2, function(obj)
        local ok, err = pcall(onCombatBoundary, obj, "entered")
        if not ok then handlerError("EnteredCombat", err) end
    end)
    local okLeft = reg("LeftCombat", 2, function(obj)
        local ok, err = pcall(onCombatBoundary, obj, "left")
        if not ok then handlerError("LeftCombat", err) end
    end)
    regTbEvent("EnteredForceTurnBased", true)
    regTbEvent("LeftForceTurnBased", false)

    local okSession = pcall(function()
        Ext.Events.SessionLoaded:Subscribe(function()
            state = {}
            SC.Debuff18.state = state
        end)
    end)

    if not (okTurn and okEnter and okLeft and okSession) then
        SC.Debuff18.installed = false
        log("install failed (listeners)")
        return
    end

    local okT = pcall(Ext.Timer.WaitForRealtime, POLL_ACTIVE, function()
        loop(POLL_ACTIVE)
    end)
    if not okT then
        SC.Debuff18.installed = false
        log("install failed (poll)")
        return
    end
    log("installed " .. DEBUFF_ID .. " poll=" .. POLL_ACTIVE .. "/" .. POLL_IDLE .. "ms")
end

return SC.Debuff18
