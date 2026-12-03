-- 奥术紊乱（#5）
--
-- 设计 v3.2 §6.4 #5（2026-12-02 修订）：
--   * 法术攻击掷骰 -2（近战/远程都算）、法术豁免 DC -1；
--   * 施法后 AC -1，持续到自身下回合开始；不可叠加；
--   * 专注检定 -1；不可叠加。
--
-- 实现：
--   * A = 角色界面可见被动 SCR_PB_DB_05（SC_Debuff_05.txt，只显示）。
--   * A* = 战斗状态 SCR_DB_05_C（SC.Debuffs 进战挂、脱战摘）：
--     Boosts 承担法术攻击掷骰 -2、SpellSaveDC(-1)、专注期间体质豁免 -1。
--   * 专注 -1 的近似：原版没有只针对专注检定的 RollBonus 类型，改用
--     IF(IsConcentrating(context.Source)):RollBonus(SavingThrow,-1,Constitution)，
--     即「专注期间所有体质豁免 -1」，不是只减专注检定（设计已知并接受）。
--   * 施法后的 AC -1 用完全隐藏状态 SCR_DB_05_AC（StatusData，无
--     DisplayName/Description/Icon，flags 禁用头像指示/渲染/浮字/战斗记录）：
--     监听 CastedSpell(5)，施法者拥有 #5 且在战斗中时
--     ApplyStatus(guid,"SCR_DB_05_AC",6,1,guid)（6 秒 = 1 回合）；
--     StackId 相同，重复施加只刷新、不叠加。
--   * 监听 TurnStarted(1)：该角色自己的回合开始时 RemoveStatus，
--     实现「持续到自身下回合开始」。
--   * 监听 LeftCombat(2)：脱战时 RemoveStatus 兜底。
--   * 风险：无 DisplayName 的状态仍可能在角色界面显示空白行；若实测仍出现，
--     说明原生无法同时「用状态 + 完全隐藏」，需要回隐藏被动或接受空白行。
SC = SC or {}
SC.Debuff05 = SC.Debuff05 or {}

local DEBUFF_ID = "SCR_DB_05"
local A_PASSIVE = "SCR_PB_DB_05"
local A_STATUS = "SCR_DB_05_C"
local AC_STATUS = "SCR_DB_05_AC"
local AC_SECONDS = 6

local warned = {}

local function log(s)
    SC.Log("debuff05: " .. tostring(s))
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
    return tostring(v)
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

local function isCharacter(guid)
    local ok, v = pcall(Osi.IsCharacter, guid)
    return ok and tonumber(v) == 1
end

local function statsDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

local function debuffDef()
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id == DEBUFF_ID then return d end
    end
    return nil
end

-- 拥有判定优先用 SC.Debuffs.Owns（与每日上限/不可重复同源）；
-- 兜底直接查 A 被动，避免 SC.DEBUFFS 还没补 passive 字段时整套失效。
local function ownsDebuff(guid)
    local d = debuffDef()
    if d and type(SC.Debuffs) == "table" and SC.Debuffs.Owns then
        local ok, v = pcall(SC.Debuffs.Owns, guid, d)
        if ok and v then return true end
    end
    return hasPassive(guid, A_PASSIVE)
end

local function onCastedSpell(caster, spell, spellType, spellField, storyActionId)
    local guid = SC.NormCharId(caster)
    if not guid then return end
    if not isCharacter(guid) then return end
    if not ownsDebuff(guid) then return end
    if not inCombat(guid) then return end

    if not statsDefined(AC_STATUS) then
        warnOnce("missing", "missing status " .. AC_STATUS .. " (apply skipped)")
        return
    end

    local ok, err = pcall(Osi.ApplyStatus, guid, AC_STATUS, AC_SECONDS, 1, guid)
    log(string.format(
        "cast AC=%s guid=%s spell=%s spellType=%s field=%s sid=%s astar=%s ok=%s%s",
        AC_STATUS, shortGuid(guid), tostring(spell), tostring(spellType),
        tostring(spellField), tostring(storyActionId),
        tostring(hasStatus(guid, A_STATUS)), tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
    if not ok then return end

    Ext.Timer.WaitFor(300, function()
        local okT, turns = pcall(Osi.GetStatusTurns, guid, AC_STATUS)
        local okL, life = pcall(Osi.GetStatusCurrentLifetime, guid, AC_STATUS)
        log("AC duration guid=" .. shortGuid(guid)
            .. " turns=" .. tostring(okT and turns or "?")
            .. " life=" .. tostring(okL and life or "?"))
    end)
end

local function onTurnStarted(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    if not isCharacter(guid) then return end
    if not hasStatus(guid, AC_STATUS) then return end
    local ok, err = pcall(Osi.RemoveStatus, guid, AC_STATUS)
    log("turn start AC remove guid=" .. shortGuid(guid)
        .. " ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
end

local function onLeftCombat(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    if not isCharacter(guid) then return end
    if not hasStatus(guid, AC_STATUS) then return end
    local ok, err = pcall(Osi.RemoveStatus, guid, AC_STATUS)
    log("left combat AC remove guid=" .. shortGuid(guid)
        .. " ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
end

function SC.Debuff05.Install()
    if SC.Debuff05.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff05.installed = true

    local okCast, errCast = pcall(function()
        Ext.Osiris.RegisterListener("CastedSpell", 5, "after",
            function(caster, spell, spellType, spellField, storyActionId)
                local ok, err = pcall(onCastedSpell, caster, spell,
                    spellType, spellField, storyActionId)
                if not ok then log("CastedSpell handler error " .. tostring(err)) end
            end)
    end)

    local okTurn, errTurn = pcall(function()
        Ext.Osiris.RegisterListener("TurnStarted", 1, "after", function(obj)
            local ok, err = pcall(onTurnStarted, obj)
            if not ok then log("TurnStarted handler error " .. tostring(err)) end
        end)
    end)

    local okLeft, errLeft = pcall(function()
        Ext.Osiris.RegisterListener("LeftCombat", 2, "after", function(obj)
            local ok, err = pcall(onLeftCombat, obj)
            if not ok then log("LeftCombat handler error " .. tostring(err)) end
        end)
    end)

    log("install CastedSpell/5 ok=" .. tostring(okCast)
        .. (okCast and "" or (" err=" .. tostring(errCast)))
        .. " TurnStarted/1 ok=" .. tostring(okTurn)
        .. (okTurn and "" or (" err=" .. tostring(errTurn)))
        .. " LeftCombat/2 ok=" .. tostring(okLeft)
        .. (okLeft and "" or (" err=" .. tostring(errLeft))))

    if not (okCast and okTurn and okLeft) then
        SC.Debuff05.installed = false
    end
end

return SC.Debuff05
