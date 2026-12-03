-- 诅咒回响（#10）
--
-- 设计 v3.2 §6.4 #10：战斗中施放法术后 50% 受到 1d10 心灵伤害
-- 并立即进行专注检定。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_10（SC_Debuff_10.txt，PassiveData + Highlighted，
--     无 Boosts，只做显示）；A* = 战斗状态 SCR_DB_10_C（由 SC.Debuffs 进战挂
--     30 秒 / 5 回合、脱战摘、长休 Clear）；效果只在 A* 存在且在战斗中生效。
--   * 监听 CastedSpell(5)（成功施放才发；被反制/失败走 CastSpellFailed；
--     护盾术等反应法术不会发 CastedSpell，天然不触发）。
--   * 过滤（探针已验证）：
--       lvl >= 1（排除戏法）
--       SpellHasSpellFlag(spell,"IsSpell") = 1（排除动作/武器技）
--       SpellType ~= "Throw"（排除投掷/药瓶）
--       CastedSpell 时 SpellCastState.Source 不是物品（srcIsItem ~= 1；
--         已学/未学卷轴都是物品施法，靠这条排除）
--       SpellBook.Spells 里该法术的 Id.SourceType ∈ {Learned, ProgressionClass,
--         ProgressionSubClass}（排除 Feat / ProgressionRace / Boost / UseAction /
--         EquippedItem / Template / SpellSet）
--   * 伤害走原生载体 SCR_DB_10_HIT_PSYCHIC（OnApplyFunctors 是
--     DealDamage(1d10,Psychic,Magical)）；专注检定交给引擎原生伤害后处理，
--     本模块不调用 OnApplyRoll / RequestActiveRoll。
--   * 概率：50%。
--   * 去重：storyActionId|caster；storyActionId 为 0/缺失时按 caster 用 300ms 窗口。
SC = SC or {}
SC.Debuff10 = SC.Debuff10 or {}

local A_STATUS = "SCR_DB_10_C"
local CARRIER = "SCR_DB_10_HIT_PSYCHIC"
local DEFAULT_CHANCE = 0.5

-- 只认角色自己的法术书来源；Feat/ProgressionRace/Boost/UseAction/EquippedItem/
-- Template/SpellSet 等一律不算（见文件头过滤说明）。
local ALLOWED_SOURCES = {
    Learned = true,
    ProgressionClass = true,
    ProgressionSubClass = true,
}

local missingLogged = {}
local seenCast = {}     -- "storyActionId|caster" -> true
local seenCount = 0
local recentCast = {}   -- caster -> true（storyActionId 为 0 时的 300ms 窗口）

local function log(msg)
    SC.Log("debuff10: " .. tostring(msg))
    SC.SaveLog()
end

local function tostr(v)
    if v == nil then return "nil" end
    return tostring(v)
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return tostring(v)
end

-- Osiris / ECS 句柄都尽量归一成 uuid。
local function guidOf(h)
    if not h then return nil end
    if type(h) == "string" then return SC.NormCharId(h) or h end
    local ok, u = pcall(function() return h:GetComponent("Uuid").EntityUuid end)
    if ok and u then return tostring(u) end
    local ok2, u2 = pcall(function() return h.Uuid.EntityUuid end)
    if ok2 and u2 then return tostring(u2) end
    return nil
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

local function statsInfo(spell)
    local out = { ok = false, level = nil, spellType = nil, flags = nil }
    pcall(function()
        local st = Ext.Stats.Get(spell)
        if not st then return end
        out.ok = true
        local okL, lv = pcall(function() return st.Level end)
        if okL then out.level = tonumber(lv) end
        local okT, tp = pcall(function() return st.SpellType end)
        if okT then out.spellType = tostring(tp) end
        local okF, fl = pcall(function() return st.SpellFlags end)
        if okF then out.flags = tostring(fl) end
    end)
    return out
end

-- 优先用 Osiris 的 IsSpell 查询；查询不可用时回退到 SpellFlags 字符串。
local function isSpell(spell, flags)
    local ok, v = pcall(Osi.SpellHasSpellFlag, spell, "IsSpell")
    if ok and v ~= nil then return tonumber(v) == 1, "query" end
    local f = tostring(flags or "")
    return f:find("IsSpell", 1, true) ~= nil, "flags"
end

-- 在施法者 SpellBook.Spells 里查该法术：返回 (found, SourceType)。
-- 实体子对象有生命周期限制，遍历整段放在同一个 pcall 闭包里（Chaos.lua:143 先例）。
local function bookSource(guid, spell)
    local found, source = false, nil
    pcall(function()
        local ent = Ext.Entity.Get(guid)
        local book = ent and ent.SpellBook
        local list = book and book.Spells
        if not list then return end
        for i = 1, #list do
            local entry = list[i]
            if entry then
                local id = nil
                pcall(function() id = entry.Id end)
                local proto = nil
                if id then pcall(function() proto = tostring(id.Prototype) end) end
                if proto == spell then
                    found = true
                    if id then pcall(function() source = tostring(id.SourceType) end) end
                    break
                end
            end
        end
    end)
    return found, source
end

-- 读 CastedSpell 这一刻的 SpellCastState：返回 (found, srcIsItem, sourceType)。
-- 探针结论：法杖/卷轴/物品施法的 Source 指向物品（Osi.IsItem(Source)=1）。
local function castSource(guid, spell)
    local found, srcIsItem, sourceType = false, nil, nil
    pcall(function()
        local ents = Ext.Entity.GetAllEntitiesWithComponent("SpellCastState")
        if not ents then return end
        for _, e in pairs(ents) do
            local st = e and e.SpellCastState
            if st then
                local proto = nil
                pcall(function() proto = tostring(st.SpellId.Prototype) end)
                if proto == spell then
                    local cg = nil
                    pcall(function() cg = guidOf(st.Caster) end)
                    if cg == nil or SC.NormCharId(cg) == guid then
                        found = true
                        pcall(function() sourceType = tostring(st.SpellId.SourceType) end)
                        local src = nil
                        pcall(function() src = guidOf(st.Source) end)
                        if src then
                            local okI, isItem = pcall(Osi.IsItem, src)
                            if okI then srcIsItem = (tonumber(isItem) == 1) end
                        end
                        break
                    end
                end
            end
        end
    end)
    return found, srcIsItem, sourceType
end

local function carrierDefined()
    local ok, st = pcall(Ext.Stats.Get, CARRIER)
    return ok and st ~= nil
end

local function chance() return DEFAULT_CHANCE end

-- 升环/变体名 -> 基础名；没有数字后缀返回 nil。
local function baseSpellOf(spell)
    local base = string.gsub(spell, "_%d+$", "")
    if base ~= spell then return base end
    return nil
end

local function onCastedSpell(caster, spell, spellType, _spellField, storyActionId)
    if SC.Debuff10.applying then return end
    local guid = SC.NormCharId(caster)
    if not guid or not isCharacter(guid) then return end

    -- 战斗类：只在 A*（本场前 5 回合）且在战斗中生效。
    if not hasStatus(guid, A_STATUS) then return end
    if not inCombat(guid) then return end

    if spell == nil then return end
    spell = tostring(spell)
    if spell == "" or spell == "nil" then return end
    if string.sub(spell, 1, 4) == "SCR_" then return end

    local stype = tostring(spellType)
    if stype == "Throw" then
        log("skip reason=throw spell=" .. spell .. " sid=" .. tostr(storyActionId))
        return
    end

    local si = statsInfo(spell)
    if not si.ok then
        log("skip reason=no-stats spell=" .. spell .. " sid=" .. tostr(storyActionId))
        return
    end
    if not si.level or si.level < 1 then
        log("skip reason=cantrip spell=" .. spell
            .. " lvl=" .. tostr(si.level) .. " sid=" .. tostr(storyActionId))
        return
    end

    local okSpell, how = isSpell(spell, si.flags)
    if not okSpell then
        log("skip reason=not-spell spell=" .. spell .. " via=" .. tostr(how)
            .. " sid=" .. tostr(storyActionId))
        return
    end

    -- 卷轴/法杖/物品施法：CastedSpell 时 SpellCastState.Source 是物品。
    local _, srcIsItem, castSourceType = castSource(guid, spell)
    if srcIsItem == true then
        log("skip reason=item-cast spell=" .. spell
            .. " castSource=" .. tostr(castSourceType)
            .. " sid=" .. tostr(storyActionId))
        return
    end

    local found, source = bookSource(guid, spell)
    if not found then
        local base = baseSpellOf(spell)
        if base then found, source = bookSource(guid, base) end
    end
    if not found then
        log("skip reason=not-in-book spell=" .. spell
            .. " castSource=" .. tostr(castSourceType)
            .. " sid=" .. tostr(storyActionId))
        return
    end
    if not ALLOWED_SOURCES[source] then
        log("skip reason=source spell=" .. spell
            .. " source=" .. tostr(source)
            .. " castSource=" .. tostr(castSourceType)
            .. " srcIsItem=" .. tostr(srcIsItem)
            .. " sid=" .. tostr(storyActionId))
        return
    end

    -- 去重：优先 storyActionId；0/缺失时用 300ms 窗口，防止重复事件多 roll。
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

    local ch = chance()
    local roll = math.random()
    if roll >= ch then
        log(string.format(
            "roll=%.3f chance=%.2f miss spell=%s source=%s srcIsItem=%s sid=%s",
            roll, ch, spell, tostr(source), tostr(srcIsItem), tostr(storyActionId)))
        return
    end

    if not carrierDefined() then
        if not missingLogged[CARRIER] then
            missingLogged[CARRIER] = true
            log("missing carrier " .. CARRIER)
        end
        return
    end

    SC.Debuff10.applying = true
    local ok, err = pcall(Osi.ApplyStatus, guid, CARRIER, 1, 1, guid)
    SC.Debuff10.applying = false
    log(string.format(
        "roll=%.3f chance=%.2f cast spell=%s source=%s srcIsItem=%s lvl=%s type=%s"
        .. " sid=%s carrier=%s ok=%s%s",
        roll, ch, spell, tostr(source), tostr(srcIsItem), tostr(si.level), stype,
        tostr(storyActionId), CARRIER, tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
end

function SC.Debuff10.Install()
    if SC.Debuff10.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff10.installed = true
    local ok, err = pcall(function()
        Ext.Osiris.RegisterListener("CastedSpell", 5, "after", function(...)
            local ok2, err2 = pcall(onCastedSpell, ...)
            if not ok2 then log("handler error " .. tostring(err2)) end
        end)
    end)
    log("install CastedSpell/5 ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    if not ok then SC.Debuff10.installed = false end
end

return SC.Debuff10
