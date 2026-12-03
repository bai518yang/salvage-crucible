-- 火线暴露（#8）
--
-- 设计 v3.2 §6.4 #8：发动武器攻击后，每回合 25% 概率获得 2 回合减益
-- （含当回合）：期间武器攻击伤害 − 与目标距离/3；若由远程攻击触发，
-- 当回合 AC −5（不叠加）。挥空也算“发动武器攻击”。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_08（只显示）；A* = SCR_DB_08_C（5 回合战斗
--     状态，只显示/门控；由 SC.Debuffs 在进战时挂、脱战摘）。
--   * 使用 UsingSpellOnTarget（命中/挥空都触发）识别武器攻击：
--     从 Ext.Stats.Get(spell).SpellRoll 的 values 判断
--     Melee/Ranged WeaponAttack；排除 UnarmedAttack、SpellAttack、ShoveCheck。
--   * 每回合一次：TurnStarted 重置 canRoll；本回合第一次武器攻击掷
--     25%，成功记 pending[sid]。
--   * CastedSpell 同 sid 到达后（攻击已完成）才挂 B/AC，避免影响触发攻击。
--   * B 按触发时距离选 SCR_DB_08_EXPOSED_<0..10>（WeaponDamage(-N)）：
--     12 秒 = 2 回合；挂之前先移除 0..10，保证刷新/不叠。
--   * AC = SCR_DB_08_AC（AC(-5)，6 秒 = 当回合）；TurnStarted / LeftCombat 移除。
SC = SC or {}
SC.Debuff08 = SC.Debuff08 or {}

local DEBUFF_ID = "SCR_DB_08"
local A_PASSIVE = "SCR_PB_DB_08"
local A_STATUS = "SCR_DB_08_C"
local B_PREFIX = "SCR_DB_08_EXPOSED_"
local B_LEGACY = "SCR_DB_08_EXPOSED"
local B_MAX = 10
local AC_STATUS = "SCR_DB_08_AC"
local DEFAULT_CHANCE = 0.25
local B_SECONDS = 12
local AC_SECONDS = 6
local PENDING_MS = 10000

local canRoll = {}   -- guid -> true（本回合尚未判定）
local pending = {}   -- tostring(sid) -> { caster, target, ranged, distance, n, spell }
local warned = {}

local function log(s)
    SC.Log("debuff08: " .. tostring(s))
    SC.SaveLog()
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return string.sub(tostring(v), 1, 12)
end

local function warnOnce(key, s)
    if warned[key] then return end
    warned[key] = true
    log(s)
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

local function effectChance() return DEFAULT_CHANCE end

local function distanceTo(caster, target)
    local ok, d = pcall(Osi.GetDistanceTo, caster, target)
    if ok and tonumber(d) then return tonumber(d) end
    return nil
end

local function distanceTier(distance)
    if not distance or distance < 0 then return 0 end
    local n = math.floor(distance / 3)
    if n < 0 then return 0 end
    if n > B_MAX then return B_MAX end
    return n
end

-- 只清掉不等于 keep 的变体；避免同一帧先移除 new 再 ApplyStatus 导致新状态也被删。
local function removeOtherExposed(guid, keep)
    for i = 0, B_MAX do
        local id = B_PREFIX .. i
        if id ~= keep then
            pcall(Osi.RemoveStatus, guid, id)
        end
    end
    pcall(Osi.RemoveStatus, guid, B_LEGACY)
end

-- SpellRoll 的 values 里是 Attack(...) 文本；收集一层 table 里的字符串。
local function rollTexts(spell)
    local out = {}
    if spell == nil or tostring(spell) == "" or tostring(spell) == "nil" then
        return out
    end
    local ok, st = pcall(Ext.Stats.Get, tostring(spell))
    if not ok or st == nil then return out end
    local roll = nil
    pcall(function() roll = st.SpellRoll end)
    if type(roll) == "string" then
        out[1] = roll
        return out
    end
    if type(roll) ~= "table" then
        if roll ~= nil then out[1] = tostring(roll) end
        return out
    end
    pcall(function()
        for _, v in pairs(roll) do
            if type(v) == "string" then
                out[#out + 1] = v
            elseif type(v) == "table" then
                local text = tostring(v)
                if text:find("Attack", 1, true) or text:find("Shove", 1, true) then
                    out[#out + 1] = text
                end
                for _, vv in pairs(v) do
                    if type(vv) == "string" then out[#out + 1] = vv end
                end
            end
        end
    end)
    return out
end

-- 返回 (是否武器攻击, 是否远程, 原始 Sp/Roll 文本或原因)
local function classifyWeapon(spell)
    local texts = rollTexts(spell)
    local joined = table.concat(texts, ";")
    if joined == "" then return false, false, "no SpellRoll" end
    if joined:find("ShoveCheck", 1, true) then return false, false, "shove" end
    if joined:find("UnarmedAttack", 1, true) then return false, false, "unarmed" end
    if joined:find("SpellAttack", 1, true) then return false, false, "spell attack" end
    if not joined:find("WeaponAttack", 1, true) then return false, false, "not weapon" end
    local ranged = joined:find("Ranged", 1, true) ~= nil
    return true, ranged, joined
end

local function onUsingSpellOnTarget(caster, target, spell, spellType, spellElement, storyActionId)
    local guid = SC.NormCharId(caster)
    local targetGuid = SC.NormCharId(target) or target
    if not guid or not isCharacter(guid) then return end
    if not hasPassive(guid, A_PASSIVE) then return end
    if not inCombat(guid) then return end
    if not hasStatus(guid, A_STATUS) then
        warnOnce("noastar|" .. guid, "skip no A* caster=" .. shortGuid(guid))
        return
    end
    if not canRoll[guid] then return end

    local sid = tonumber(storyActionId)
    if not sid or sid == 0 then
        warnOnce("nosid|" .. tostring(spell), "skip no sid spell=" .. tostring(spell))
        return
    end

    local weapon, ranged, why = classifyWeapon(spell)
    if not weapon then
        warnOnce("notweapon|" .. tostring(spell), "skip spell=" .. tostring(spell)
            .. " type=" .. tostring(spellType) .. " why=" .. tostring(why))
        return
    end

    -- 先消耗本回合判定，避免多段/多目标重复掷骰。
    canRoll[guid] = false
    local chance = effectChance()
    local roll = math.random()
    local success = roll < chance
    local key = tostring(sid)
    local distance = distanceTo(guid, targetGuid)
    local n = distanceTier(distance)
    if not distance then
        warnOnce("nodist|" .. guid, "distance unavailable caster=" .. shortGuid(guid)
            .. " target=" .. shortGuid(targetGuid) .. " -> n=0")
    end
    if success then
        pending[key] = {
            caster = guid,
            target = targetGuid,
            ranged = ranged,
            distance = distance,
            n = n,
            spell = tostring(spell),
        }
        pcall(Ext.Timer.WaitFor, PENDING_MS, function()
            if pending[key] then
                pending[key] = nil
                log("pending timeout sid=" .. tostring(sid))
            end
        end)
    end
    log(string.format(
        "roll caster=%s target=%s spell=%s ranged=%s sid=%s distance=%s n=%d chance=%.2f roll=%.3f success=%s rollText=%s",
        shortGuid(guid), shortGuid(targetGuid), tostring(spell), tostring(ranged),
        tostring(sid), tostring(distance), n, chance, roll, tostring(success), tostring(why)))
end

local function onCastedSpell(caster, spell, spellType, spellElement, storyActionId)
    local guid = SC.NormCharId(caster)
    local sid = tonumber(storyActionId)
    if not guid or not sid or sid == 0 then return end
    local key = tostring(sid)
    local p = pending[key]
    if not p then return end
    pending[key] = nil

    if p.caster ~= guid then
        log("skip caster mismatch sid=" .. tostring(sid)
            .. " pending=" .. shortGuid(p.caster) .. " got=" .. shortGuid(guid))
        return
    end
    if not inCombat(guid) then
        log("skip not-in-combat sid=" .. tostring(sid))
        return
    end
    if not hasPassive(guid, A_PASSIVE) or not hasStatus(guid, A_STATUS) then
        log("skip no A/A* sid=" .. tostring(sid))
        return
    end

    local n = p.n or 0
    if n < 0 then n = 0 elseif n > B_MAX then n = B_MAX end
    local status = B_PREFIX .. n
    local existed = hasStatus(guid, status)
    removeOtherExposed(guid, status)
    local okB, errB = pcall(Osi.ApplyStatus, guid, status, B_SECONDS, 1, guid)
    local okA, errA = false, "not-ranged"
    if p.ranged then
        okA, errA = pcall(Osi.ApplyStatus, guid, AC_STATUS, AC_SECONDS, 1, guid)
    end
    log(string.format(
        "apply caster=%s spell=%s ranged=%s sid=%s distance=%s n=%d status=%s existed=%s B=%s%s AC=%s%s",
        shortGuid(guid), tostring(spell), tostring(p.ranged), tostring(sid),
        tostring(p.distance), n, status, tostring(existed),
        tostring(okB), okB and "" or (" err=" .. tostring(errB)),
        tostring(okA), okA and "" or (" err=" .. tostring(errA))))

    -- 帧末 ApplyStatus 若被移除命令盖掉，100ms 后确认一次；缺失则补挂一次。
    pcall(Ext.Timer.WaitFor, 100, function()
        local present = hasStatus(guid, status)
        log("apply verify caster=" .. shortGuid(guid)
            .. " status=" .. status .. " present=" .. tostring(present))
        if not present and inCombat(guid) then
            local ok2, err2 = pcall(Osi.ApplyStatus, guid, status, B_SECONDS, 1, guid)
            log("apply retry caster=" .. shortGuid(guid)
                .. " status=" .. status .. " ok=" .. tostring(ok2)
                .. (ok2 and "" or (" err=" .. tostring(err2))))
        end
    end)
end

local function onTurnStarted(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    canRoll[guid] = true
    if hasStatus(guid, AC_STATUS) then
        local ok, err = pcall(Osi.RemoveStatus, guid, AC_STATUS)
        log("turn start AC remove caster=" .. shortGuid(guid)
            .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end
end

local function onLeftCombat(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    canRoll[guid] = nil
    for k, p in pairs(pending) do
        if p.caster == guid then pending[k] = nil end
    end
    if hasStatus(guid, AC_STATUS) then
        local ok, err = pcall(Osi.RemoveStatus, guid, AC_STATUS)
        log("left combat AC remove caster=" .. shortGuid(guid)
            .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end
end

local function register(name, arity, fn)
    local ok, err = pcall(Ext.Osiris.RegisterListener, name, arity, "after",
        function(...)
            local ok2, err2 = pcall(fn, ...)
            if not ok2 then log("handler error " .. name .. " " .. tostring(err2)) end
        end)
    log("register " .. name .. "/" .. arity
        .. " ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
end

function SC.Debuff08.Install()
    if SC.Debuff08.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff08.installed = true
    register("UsingSpellOnTarget", 6, onUsingSpellOnTarget)
    register("CastedSpell", 5, onCastedSpell)
    register("TurnStarted", 1, onTurnStarted)
    register("LeftCombat", 2, onLeftCombat)
    log("installed")
end

return SC.Debuff08
