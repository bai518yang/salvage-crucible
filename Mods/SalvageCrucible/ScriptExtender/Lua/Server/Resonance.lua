-- 生机共鸣（#18）：固定 DC15 的主属性/熟练豁免（独立于专注）。
--
-- 流程（0.164.0 重做）：
--   1. 演奏者受击（DealDamage，Target = 演奏者且身上有 SCR_RESONANCE_PERFORM）；
--   2. 脚本施加 SCR_RESONANCE_SAVE_<属性>：带 TooltipSave / SavingThrow /
--      OnApplyRoll "not SavingThrow(Ability.X,15)"，引擎掷骰并写原生战斗记录；
--   3. 引擎结算后执行状态上的 OnApplySuccess（豁免失败）/ OnApplyFail（豁免成功），
--      施加**无名隐藏状态** SCR_RES_SAVE_FAILED / SCR_RES_SAVE_PASSED 给脚本发信号；
--      这两个状态没有 DisplayName 且 DisableCombatlog，不会多出「获得状态」行；
--   4. 脚本收到信号：失败 -> 停止演奏；成功 -> 只记日志。
--      两者都**延迟**再撤掉豁免状态，等引擎把战斗记录写出去（0.160 的
--      「来源变空白」就是因为在 OnApplySuccess 里当场撤了来源状态）。
SC = SC or {}
SC.Resonance = SC.Resonance or {}
SC.Resonance.seen = SC.Resonance.seen or {}
SC.Resonance.ability = SC.Resonance.ability or {}

local PERFORM = "SCR_RESONANCE_PERFORM"
local OWNER = "SCR_RESONANCE_OWNER"
local SAVE_PREFIX = "SCR_RESONANCE_SAVE_"
local NOTIFY_FAIL = "SCR_RES_SAVE_FAILED"
local NOTIFY_PASS = "SCR_RES_SAVE_PASSED"
local SAVE_TIMEOUT_MS = 2500   -- 掷骰结果不回来时的兜底（按「成功」处理，保持演奏）
local REMOVE_DELAY_MS = 900    -- 战斗记录落盘后再撤状态，避免来源变空白
local REAPPLY_DELAY_MS = 200   -- 旧豁免状态还在时先撤、隔一帧再挂
local DC = 15
local ABILITY_NAMES = { "Strength", "Dexterity", "Constitution", "Intelligence", "Wisdom", "Charisma" }
local ABILITY_INDEX = { 2, 3, 4, 5, 6, 7 }
local MARKER = {
    Strength = "SCR_RES_ABILITY_STR", Dexterity = "SCR_RES_ABILITY_DEX",
    Constitution = "SCR_RES_ABILITY_CON", Intelligence = "SCR_RES_ABILITY_INT",
    Wisdom = "SCR_RES_ABILITY_WIS", Charisma = "SCR_RES_ABILITY_CHA",
}
local ABILITY_CODE = {
    Strength = "STR", Dexterity = "DEX", Constitution = "CON",
    Intelligence = "INT", Wisdom = "WIS", Charisma = "CHA",
}

local CONTROL_GROUPS = {
    "SG_Incapacitated", "SG_Prone", "SG_Unconscious", "SG_Stunned",
    "SG_Frightened", "SG_Charmed", "SG_Restrained", "SG_Petrified",
    "SG_Paralyzed", "SG_Sleeping",
}
local CONTROL_TYPES = { INCAPACITATED = true, KNOCKED_DOWN = true }

local savePassives = nil   -- abilityName -> { passiveName = true }
local pending = {}         -- guid -> { status = 豁免状态名, timer = 兜底计时器 }

local function log(s)
    SC.Log("resonance: " .. s)
    SC.SaveLog()
end

local function shortGuid(guid)
    local s = tostring(guid or "?")
    return s:sub(1, 8)
end

local function guidOf(h)
    if not h then return nil end
    local ok, u = pcall(function() return h:GetComponent("Uuid").EntityUuid end)
    if ok and u then return tostring(u) end
    local ok2, u2 = pcall(function() return h.Uuid.EntityUuid end)
    if ok2 and u2 then return tostring(u2) end
    return nil
end

local function hasStatus(guid, status)
    local ok, v = pcall(Osi.HasActiveStatus, guid, status)
    return ok and tonumber(v) == 1
end

local function hasPassive(guid, passive)
    local ok, v = pcall(Osi.HasPassive, guid, passive)
    return ok and tonumber(v) == 1
end

-- 0.166.0：reaction（反应/中断）不应该结束演奏，但引擎在反应后会让 PERFORM 触发
-- OnRemovePerformanceRequest 被移除。这里在「演奏中用了反应」时打标记，
-- PERFORM 被移除时按标记自动恢复演奏（不消耗动作）。
local recentInterrupt = {}   -- guid -> true（短窗口）
local stopping = {}          -- guid -> true（我们主动 stop 的标记）
local REACTION_WINDOW_MS = 2500
local RESTORE_DELAY_MS = 300

local function stop(guid, why)
    stopping[guid] = true
    Ext.Timer.WaitFor(2000, function() stopping[guid] = nil end)
    pcall(Osi.RemoveStatus, guid, OWNER)
    pcall(Osi.RemoveStatus, guid, PERFORM)
    log("stop why=" .. tostring(why))
end

local function isControl(status)
    local ok, st = pcall(Ext.Stats.Get, status)
    if ok and st then
        local stype = nil
        pcall(function() stype = tostring(st.StatusType) end)
        if stype and CONTROL_TYPES[stype] then return true, "type=" .. stype end
        local groups = nil
        pcall(function() groups = tostring(st.StatusGroups) end)
        if groups and groups ~= "" then
            for _, g in ipairs(CONTROL_GROUPS) do
                if string.find(groups, g, 1, true) then return true, "group=" .. g end
            end
        end
    end
    if status == "FEIGN_DEATH" or status == "IRRESISTIBLE_DANCE" then
        return true, "fallback"
    end
    return false
end

-- 扫描被动，建立「哪些被动提供 SavingThrow 熟练」的映射
local function buildSavePassives()
    if savePassives then return end
    savePassives = {}
    for _, a in ipairs(ABILITY_NAMES) do savePassives[a] = {} end
    local ok, names = pcall(Ext.Stats.GetStats, "PassiveData")
    if not ok or not names then return end
    for _, name in ipairs(names) do
        local ok2, st = pcall(Ext.Stats.Get, name)
        if ok2 and st then
            local boosts = nil
            pcall(function() boosts = tostring(st.Boosts) end)
            if boosts and boosts ~= "" then
                for _, a in ipairs(ABILITY_NAMES) do
                    if string.find(boosts, "ProficiencyBonus(SavingThrow," .. a .. ")", 1, true)
                        or string.find(boosts, "ProficiencyBonus(SavingThrow, " .. a .. ")", 1, true) then
                        savePassives[a][name] = true
                    end
                end
            end
        end
    end
end

local function setMarker(guid, ability)
    for _, a in ipairs(ABILITY_NAMES) do
        pcall(Osi.RemoveStatus, guid, MARKER[a])
    end
    if ability then
        pcall(Osi.ApplyStatus, guid, MARKER[ability], -1)
    end
end

local function markerAbility(guid)
    for _, a in ipairs(ABILITY_NAMES) do
        if hasStatus(guid, MARKER[a]) then return a end
    end
    return nil
end

-- 返回该角色最适合作为豁免属性的 ability 名称与调整值
local function computeAbility(guid)
    local ok, st = pcall(function() return Ext.Entity.Get(guid).Stats end)
    if not ok or not st then return nil end
    local prof = tonumber(st.ProficiencyBonus) or 0
    buildSavePassives()
    local best, bestVal, bestMod = nil, nil, nil
    for i, a in ipairs(ABILITY_NAMES) do
        local idx = ABILITY_INDEX[i]
        local mod = tonumber(st.AbilityModifiers and st.AbilityModifiers[idx]) or 0
        local bonus = 0
        if prof > 0 then
            for passive in pairs(savePassives[a] or {}) do
                if hasPassive(guid, passive) then bonus = prof break end
            end
        end
        local val = mod + bonus
        if bestVal == nil or val > bestVal then
            best, bestVal, bestMod = a, val, mod
        end
    end
    if best then
        SC.Resonance.ability[guid] = { name = best, mod = bestMod, val = bestVal }
        setMarker(guid, best)
        log("ability=" .. best .. " mod=" .. tostring(bestMod) .. " total=" .. tostring(bestVal))
    end
    return SC.Resonance.ability[guid]
end

local function abilityFor(guid)
    local cached = SC.Resonance.ability[guid]
    if cached then return cached end
    local marked = markerAbility(guid)
    if marked then
        local idx = ABILITY_INDEX[1]
        for i, a in ipairs(ABILITY_NAMES) do
            if a == marked then idx = ABILITY_INDEX[i] break end
        end
        local mod = 0
        pcall(function()
            local st = Ext.Entity.Get(guid).Stats
            mod = tonumber(st.AbilityModifiers and st.AbilityModifiers[idx]) or 0
        end)
        SC.Resonance.ability[guid] = { name = marked, mod = mod }
        return SC.Resonance.ability[guid]
    end
    return computeAbility(guid)
end

function SC.Resonance.Reset()
    SC.Resonance.ability = {}
    pending = {}
    savePassives = nil
end

function SC.Resonance.RefreshAll()
    SC.Resonance.Reset()
    local members = SC.Aura and SC.Aura.Members and SC.Aura.Members() or {}
    for _, guid in ipairs(members) do
        if hasPassive(guid, "SCR_PB_18") then
            computeAbility(guid)
        end
    end
end

-- 洗点/升级后重算单个角色的豁免属性（属性/熟练加值会变）
function SC.Resonance.RefreshOne(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    SC.Resonance.ability[guid] = nil
    if hasPassive(guid, "SCR_PB_18") then
        computeAbility(guid)
        log("ability refreshed guid=" .. shortGuid(guid))
    end
end

-- 清掉豁免状态与两个通知状态（延迟调用，等战斗记录写出去）
local function clearSaveMarks(guid)
    for _, a in ipairs(ABILITY_NAMES) do
        pcall(Osi.RemoveStatus, guid, SAVE_PREFIX .. ABILITY_CODE[a])
    end
    pcall(Osi.RemoveStatus, guid, NOTIFY_FAIL)
    pcall(Osi.RemoveStatus, guid, NOTIFY_PASS)
end

-- 一次豁免结束：记日志、按结果停演奏、延迟清理状态
local function finishSave(guid, line, stopWhy)
    local p = pending[guid]
    pending[guid] = nil
    if p then
        if p.timer then pcall(Ext.Timer.Cancel, p.timer) end
        if line then log(line .. " guid=" .. shortGuid(guid)) end
    elseif line then
        log("result without pending: " .. tostring(line))
    end
    if stopWhy and hasStatus(guid, PERFORM) then stop(guid, stopWhy) end
    Ext.Timer.WaitFor(REMOVE_DELAY_MS, function()
        clearSaveMarks(guid)
        SC.SaveLog()
    end)
end

-- 施加豁免状态；先清掉上一轮残留（豁免状态 + 通知状态）再挂，保证引擎重新掷骰
local function beginSave(guid, status)
    local p = { status = status }
    pending[guid] = p
    pcall(Osi.RemoveStatus, guid, status)
    pcall(Osi.RemoveStatus, guid, NOTIFY_FAIL)
    pcall(Osi.RemoveStatus, guid, NOTIFY_PASS)
    Ext.Timer.WaitFor(REAPPLY_DELAY_MS, function()
        if pending[guid] ~= p then return end
        local ok, err = pcall(Osi.ApplyStatus, guid, status, 1)
        log("apply-save-status " .. status .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end)
    -- 兜底：通知状态的事件万一没到，超时后按状态是否存在补判一次
    p.timer = Ext.Timer.WaitFor(SAVE_TIMEOUT_MS, function()
        if pending[guid] ~= p then return end
        if hasStatus(guid, NOTIFY_FAIL) then
            finishSave(guid, "save failed (late)", "save-fail")
        elseif hasStatus(guid, NOTIFY_PASS) then
            finishSave(guid, "save success (late)", nil)
        else
            finishSave(guid, "save no-result (" .. tostring(status) .. "), keep playing", nil)
        end
    end)
end

local function onDealDamage(e)
    if not e then return end
    local target = guidOf(e.Target)
    if not target then return end
    if not hasStatus(target, PERFORM) then return end
    local sid = nil
    pcall(function() sid = e.StoryActionId end)
    if not sid or tonumber(sid) == 0 then return end
    local key = tostring(sid) .. "|" .. target
    if SC.Resonance.seen[key] then return end
    SC.Resonance.seen[key] = true
    if not SC.Resonance.clean then
        SC.Resonance.clean = true
        Ext.Timer.WaitFor(3000, function()
            SC.Resonance.seen = {}
            SC.Resonance.clean = false
        end)
    end
    if pending[target] then
        log("save pending, skip hit")
        return
    end
    local ab = abilityFor(target)
    if not ab then return end
    local code = ABILITY_CODE[ab.name]
    if not code then return end
    beginSave(target, SAVE_PREFIX .. code)
end

-- 反应打断后恢复演奏：重新挂 OWNER（2 回合）+ SELF + PERFORM；技能被动与 15m 光环
-- 分别由 OnStatus(OWNER) / Aura 的 StatusApplied 钩子自动恢复。
local restoreGuard = {}   -- guid -> { n = 次数, at = 毫秒 }
local function restorePerformance(guid, why)
    Ext.Timer.WaitFor(RESTORE_DELAY_MS, function()
        if hasStatus(guid, PERFORM) or hasStatus(guid, OWNER) then return end
        if not hasPassive(guid, "SCR_PB_18") then return end
        -- 防止「恢复→又被摘→再恢复」循环：5 秒内最多 3 次
        local now = 0
        pcall(function() now = tonumber(Ext.Timer.MonotonicTime()) or 0 end)
        local g = restoreGuard[guid]
        if g and (now - g.at) < 5000 then
            if g.n >= 3 then
                log("restore suppressed (loop guard)")
                return
            end
            g.n = g.n + 1
            g.at = now
        else
            restoreGuard[guid] = { n = 1, at = now }
        end
        pcall(Osi.ApplyStatus, guid, OWNER, 2)
        pcall(Osi.ApplyStatus, guid, "SCR_RESONANCE_SELF", -1)
        pcall(Osi.ApplyStatus, guid, PERFORM, -1)
        log("perform restored after reaction (" .. tostring(why) .. ")")
    end)
end

-- 开始/结束演奏时切换技能；失败则保留两个技能
-- status 变化也包括我们自己的豁免/通知状态
function SC.Resonance.OnStatus(guid, status, applied)
    if applied and status == NOTIFY_FAIL then
        finishSave(guid, "save failed", "save-fail")
        return
    end
    if applied and status == NOTIFY_PASS then
        finishSave(guid, "save success", nil)
        return
    end
    if status == "SCR_RESONANCE_FAIL" and applied then
        pcall(Osi.OpenMessageBox, guid, "共鸣演奏失败：需要装备乐器才能演奏。")
        pcall(Osi.AddActionPoints, guid, 1)
        pcall(Osi.RemoveStatus, guid, status)
        log("no instrument, action refunded")
        return
    end
    if status == PERFORM then
        if not applied then
            local wasStop = stopping[guid]
            local wasReaction = recentInterrupt[guid]
            stopping[guid] = nil
            recentInterrupt[guid] = nil
            log("perform removed (stop=" .. tostring(wasStop)
                .. " reaction=" .. tostring(wasReaction) .. ")")
            local p = pending[guid]
            if p then
                pending[guid] = nil
                if p.timer then pcall(Ext.Timer.Cancel, p.timer) end
                log("save cancelled: performance ended")
                Ext.Timer.WaitFor(REMOVE_DELAY_MS, function()
                    clearSaveMarks(guid)
                    SC.SaveLog()
                end)
            end
            if not wasStop and wasReaction then
                restorePerformance(guid, "reaction")
            end
        end
        return
    end
    if applied and hasStatus(guid, PERFORM) then
        local ctrl, why = isControl(status)
        if ctrl then
            log("control (" .. tostring(why) .. ") " .. tostring(status))
            stop(guid, "control:" .. tostring(status))
            return
        end
    end
    if status ~= OWNER then return end
    local skillPassive = "SCR_PB_18_SKILL"
    if applied then
        pcall(Osi.RemovePassive, guid, skillPassive)
        if not SC.Resonance.ability[guid] then computeAbility(guid) end
    else
        pcall(Osi.AddPassive, guid, skillPassive)
    end
    SC.SaveLog()
end

function SC.Resonance.Install()
    local ok, err = pcall(function()
        Ext.Events.DealDamage:Subscribe(function(e)
            local ok2, err2 = pcall(onDealDamage, e)
            if not ok2 then log("deal error " .. tostring(err2)) end
        end)
    end)
    log("install DealDamage ok=" .. tostring(ok) .. " err=" .. tostring(err))
    -- 诊断 + 标记（0.165.0 起）：演奏中的角色用了反应中断时记一行；
    -- 反应会让引擎摘掉 PERFORM，这里留下标记，供 PERFORM 被移除时自动恢复。
    local okI = pcall(function()
        Ext.Osiris.RegisterListener("ReactionInterruptUsed", 3, "after", function(obj, id)
            local g = SC.NormCharId and SC.NormCharId(obj) or tostring(obj)
            if g and (hasStatus(g, PERFORM) or hasStatus(g, OWNER)) then
                recentInterrupt[g] = true
                Ext.Timer.WaitFor(REACTION_WINDOW_MS, function() recentInterrupt[g] = nil end)
                log("interrupt used id=" .. tostring(id) .. " by " .. shortGuid(g) .. " (performing)")
            end
        end)
    end)
    log("install interrupt listener ok=" .. tostring(okI))
end
