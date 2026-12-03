-- 元素易伤（#6）
--
-- 设计 v3.2 §6.4 #6：战斗中每次受到攻击，额外受 2 点随机元素伤害
-- （元素在获得 debuff 时确定）。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_06_<E>（只显示）；A* = SCR_DB_06_C_<E>
--     （战斗状态，只显示；由 SC.Debuffs 在进战时挂、脱战摘）。
--   * 额外伤害不能在 A* 被动里做：实测 OnDamaged 的 DealDamage(SELF,...)
--     在部分上下文会把伤害结算到攻击者。改为脚本在 DealDamage 事件里
--     给目标挂隐藏载体状态 SCR_DB_06_HIT_<E>；载体的 OnApplyFunctors 是
--     DealDamage(2,<E>,Magical)，走引擎伤害管线，战斗记录能带出元素类型。
--   * 目标必须是角色、拥有某个 #6 元素被动、对应 A* 存在、且在战斗中。
--   * 攻击判定：优先 Hit.SpellAttackType（非空且非 None/0 = 攻击）；
--     兜底 HitWith=Weapon / 投掷法术名 / Throw_FrenziedThrow。
--   * 去重：StoryActionId|target；applying 防本脚本自伤递归。
SC = SC or {}
SC.Debuff06 = SC.Debuff06 or {}

local DAMAGE = 2
local CARRIER_PREFIX = "SCR_DB_06_HIT_"

local ELEMENTS = {
    { element = "Acid",      passive = "SCR_PB_DB_06_ACID",      status = "SCR_DB_06_C_ACID" },
    { element = "Cold",      passive = "SCR_PB_DB_06_COLD",      status = "SCR_DB_06_C_COLD" },
    { element = "Fire",      passive = "SCR_PB_DB_06_FIRE",      status = "SCR_DB_06_C_FIRE" },
    { element = "Force",     passive = "SCR_PB_DB_06_FORCE",     status = "SCR_DB_06_C_FORCE" },
    { element = "Lightning", passive = "SCR_PB_DB_06_LIGHTNING", status = "SCR_DB_06_C_LIGHTNING" },
    { element = "Necrotic",  passive = "SCR_PB_DB_06_NECROTIC",  status = "SCR_DB_06_C_NECROTIC" },
    { element = "Poison",    passive = "SCR_PB_DB_06_POISON",    status = "SCR_DB_06_C_POISON" },
    { element = "Psychic",   passive = "SCR_PB_DB_06_PSYCHIC",   status = "SCR_DB_06_C_PSYCHIC" },
    { element = "Radiant",   passive = "SCR_PB_DB_06_RADIANT",   status = "SCR_DB_06_C_RADIANT" },
    { element = "Thunder",   passive = "SCR_PB_DB_06_THUNDER",   status = "SCR_DB_06_C_THUNDER" },
}

local warned = {}
local missingCarrier = {}
local function log(s)
    SC.Log("debuff06: " .. tostring(s))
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

local function guidOf(h)
    if not h then return nil end
    if type(h) == "string" then
        return SC.NormCharId(h) or h
    end
    local ok, u = pcall(function() return h:GetComponent("Uuid").EntityUuid end)
    if ok and u then return SC.NormCharId(tostring(u)) or tostring(u) end
    local ok2, u2 = pcall(function() return h.Uuid.EntityUuid end)
    if ok2 and u2 then return SC.NormCharId(tostring(u2)) or tostring(u2) end
    return nil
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

local function isCharacter(guid)
    local ok, v = pcall(Osi.IsCharacter, guid)
    return ok and tonumber(v) == 1
end

local function elementOf(guid)
    for _, e in ipairs(ELEMENTS) do
        if hasPassive(guid, e.passive) then return e end
    end
    return nil
end

local function carrierOf(element)
    return CARRIER_PREFIX .. string.upper(element)
end

-- 载体状态是否真的注册进了 stats（缺失时只打一次日志再跳过）。
local function carrierDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

-- 返回 (是否攻击, 判定依据)。优先 SpellAttackType；武器/投掷走 HitWith/Throwing 兜底。
-- 非攻击法术（如魔法飞弹：SpellAttackType=None、HitWith=None）返回 false。
local function isAttack(hit, spell)
    if not hit then return false, "no-hit" end
    local sat = nil
    pcall(function() sat = tostring(hit.SpellAttackType) end)
    if sat and sat ~= "" and sat ~= "None" and sat ~= "0" then
        return true, "SpellAttackType=" .. sat
    end
    local hw = nil
    pcall(function() hw = tostring(hit.HitWith) end)
    if hw == "Weapon" then return true, "HitWith=Weapon" end
    -- Throwing 是 EntityHandle；只在法术名确实是投掷时采用，避免把普通法术误判成攻击。
    local throwing = nil
    pcall(function() throwing = hit.Throwing end)
    if throwing ~= nil and spell and tostring(spell):find("Throw", 1, true) then
        return true, "Throwing spell=" .. tostring(spell)
    end
    if spell == "Throw_FrenziedThrow" then return true, "spell=" .. tostring(spell) end
    return false, "non-attack spell=" .. tostring(spell)
        .. " type=" .. tostring(sat) .. " hitwith=" .. tostring(hw)
end

local function onDealDamage(e)
    if SC.Debuff06.applying then return end
    if not e then return end

    local target = guidOf(e.Target)
    if not target or not isCharacter(target) then return end
    local elem = elementOf(target)
    if not elem then return end
    if not inCombat(target) then return end

    if not hasStatus(target, elem.status) then
        warnOnce("noastar|" .. target .. "|" .. elem.element,
            "skip no A* target=" .. shortGuid(target)
            .. " element=" .. elem.element)
        return
    end

    local hit = e.Hit
    local spell = nil
    if hit then
        pcall(function() spell = tostring(hit.SpellId) end)
    end
    local attack, why = isAttack(hit, spell)
    if not attack then
        warnOnce("nonattack|" .. tostring(spell) .. "|" .. why,
            "skip " .. why .. " target=" .. shortGuid(target))
        return
    end

    local caster = guidOf(e.Caster)
    if not caster then
        warnOnce("nocaster|" .. target,
            "skip no caster target=" .. shortGuid(target)
            .. " spell=" .. tostring(spell))
        return
    end

    local sid = tonumber(e.StoryActionId) or 0
    if sid == 0 and hit then
        local hs = nil
        pcall(function() hs = tonumber(hit.StoryActionId) end)
        sid = hs or 0
    end
    if sid == 0 then
        sid = "t" .. tostring(SC.Server and SC.Server.ticks or 0)
    end

    local key = tostring(sid) .. "|" .. target
    local seen = SC.Debuff06.seen
    if not seen then
        seen = {}
        SC.Debuff06.seen = seen
    end
    if seen[key] then return end
    seen[key] = true
    if not seen.__clean then
        seen.__clean = true
        pcall(Ext.Timer.WaitFor, 3000, function()
            SC.Debuff06.seen = {}
        end)
    end

    local carrier = carrierOf(elem.element)
    if not carrierDefined(carrier) then
        if not missingCarrier[carrier] then
            missingCarrier[carrier] = true
            log("missing carrier " .. carrier .. " element=" .. elem.element)
        end
        return
    end

    -- applying：载体 OnApplyFunctors 的 DealDamage 会再触发 DealDamage 事件，
    -- 必须挡住本模块自己的伤害事件；载体伤害预期没有攻击信息，异步时也会被 isAttack 再挡一次。
    SC.Debuff06.applying = true
    local ok, err = pcall(Osi.ApplyStatus, target, carrier, 1, 1, caster)
    SC.Debuff06.applying = false
    log(string.format(
        "hit target=%s caster=%s elem=%s dmg=%d carrier=%s spell=%s why=%s sid=%s ok=%s%s",
        shortGuid(target), shortGuid(caster), elem.element, DAMAGE, carrier,
        tostring(spell), why, tostring(sid), tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
end

function SC.Debuff06.Install()
    if SC.Debuff06.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff06.installed = true
    local ok, err = pcall(function()
        Ext.Events.DealDamage:Subscribe(function(e)
            local ok2, err2 = pcall(onDealDamage, e)
            if not ok2 then log("handler error " .. tostring(err2)) end
        end)
    end)
    log("install DealDamage ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    if not ok then SC.Debuff06.installed = false end
end

return SC.Debuff06
