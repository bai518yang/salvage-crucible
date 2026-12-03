-- 混沌浪潮（#10）
--
-- 规则：
--   自己施放 ≥1 环法术（戏法除外）时，隐藏反应 SCR_Interrupt_Chaos 掷 d20：
--     DC11 通过（50%）→ 原版反制打断这次施法（环位/动作照扣，引擎原生），
--         脚本随后给状态 C（1 回合，图标 = 抽到的法术，显示在头像下）
--         + 该法术的「免费版」技能（本回合可用一次，不消耗法术位/动作/附赠动作）；
--     DC11 未过（50%）→ 反应不产生效果，原法术正常释放。
--   状态 C 存在期间反应暂停（SCR_CHAOS_PAUSE），避免释放免费法术时再次被反制。
--   C 由脚本在回合结束时清理：移除免费版技能 + 两个状态。
SC = SC or {}
SC.Chaos = SC.Chaos or {}

local PASSIVE = "SCR_PB_10"
local INTERRUPT = "SCR_Interrupt_Chaos"
local PAUSE = "SCR_CHAOS_PAUSE"
local GRANT = "SCR_CHAOS_GRANT"
local C_TEMPLATE = "SCR_CHAOS_C_STATIC"
local CASTABLE = {
    Target = true, Projectile = true, Shout = true, Zone = true, Wall = true,
    Rush = true, Throw = true, Teleportation = true, ProjectileStrike = true,
}

local freeCache = {}    -- 原法术名 -> 免费版 stats 名
local visCache = {}     -- 原法术名 -> 可见状态 stats 名
local active = {}       -- guid -> { free = 免费版名, vis = 可见状态名, spell = 原法术名 }
local uid = 0
local trigSeq = 0

local function log(s)
    SC.Log("chaos: " .. s)
    SC.SaveLog()
end

local function shortGuid(guid)
    return tostring(guid or "?"):sub(1, 8)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function countKeys(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- 只统计「消耗法术位的法术」：Level >= 1、非仪式、非常规容器、可施放类型、
-- 且不是反应法术（反应法术：UseCosts 含 ReactionActionPoint / 带 InterruptPrototype /
-- 被任意 InterruptData 的 UseSpell 引用，例如 Hellish Rebuke 本身没有 UseCosts）。
local function spellInfo(name)
    if type(name) ~= "string" or name == "" then return nil end
    if name:sub(1, 4) == "SCR_" then return nil end
    local ok, st = pcall(Ext.Stats.Get, name)
    if not ok or not st then return nil end
    local info = {}
    pcall(function() info.level = tonumber(st.Level) or 0 end)
    pcall(function() info.kind = tostring(st.SpellType) end)
    pcall(function() info.icon = tostring(st.Icon) end)
    pcall(function() info.useCosts = tostring(st.UseCosts) end)
    local ritual = nil
    pcall(function() ritual = st.RitualCosts end)
    -- 运行时 RitualCosts 对普通法术返回空串，只有非空字符串才是仪式
    info.ritual = (type(ritual) == "string") and ritual ~= "" and ritual ~= "nil"
    local cont = nil
    pcall(function() cont = st.ContainerSpells end)
    info.container = false
    if cont ~= nil then
        local n = 0
        pcall(function() n = #cont end)
        info.container = n > 0
    end
    local cid = nil
    pcall(function() cid = st.SpellContainerID end)
    if cid ~= nil then
        local cs = tostring(cid)
        if cs ~= "" and cs ~= "nil" and cs ~= "00000000-0000-0000-0000-000000000000" then
            info.container = true
        end
    end
    local proto = nil
    pcall(function() proto = st.InterruptPrototype end)
    info.interruptPrototype = proto ~= nil and tostring(proto) ~= "" and tostring(proto) ~= "nil"
    return info
end

local function scanFunctors(v, out)
    if type(v) == "string" then
        for sp in v:gmatch("UseSpell%([^,%(%)]*,%s*([%w_]+)") do out[sp] = true end
        for sp in v:gmatch("UseSpell%(%s*([%w_]+)") do out[sp] = true end
    elseif type(v) == "table" then
        for _, item in ipairs(v) do
            if type(item) == "string" then
                for sp in item:gmatch("UseSpell%([^,%(%)]*,%s*([%w_]+)") do out[sp] = true end
            elseif type(item) == "table" then
                for _, x in pairs(item) do
                    if type(x) == "string" then
                        for sp in x:gmatch("UseSpell%([^,%(%)]*,%s*([%w_]+)") do out[sp] = true end
                    end
                end
            end
        end
    end
end

-- 反应法术黑名单：扫描所有 InterruptData 里 UseSpell(...) 引用的法术。
local reactionSpells = nil
local function buildReactionBlacklist()
    if reactionSpells then return reactionSpells end
    reactionSpells = {}
    local ok, names = pcall(Ext.Stats.GetStats, "InterruptData")
    if ok and names then
        for _, n in ipairs(names) do
            local okS, st = pcall(Ext.Stats.Get, n)
            if okS and st then
                for _, field in ipairs({ "Properties", "Success", "Failure" }) do
                    local v = nil
                    pcall(function() v = st[field] end)
                    scanFunctors(v, reactionSpells)
                end
            end
        end
    end
    return reactionSpells
end

-- 反应法术判定：
--   1) 带 InterruptPrototype（如法术反制）；
--   2) UseCosts 含 ReactionActionPoint（如 Shield）；
--   3) 没有动作/附赠动作消耗（如 Hellish Rebuke 由反应直接放出，本身没有 UseCosts）；
--   4) 被任意 InterruptData 的 UseSpell 引用（黑名单）。
local function isReactionSpell(name, info, blacklist)
    if blacklist[name] then return true end
    if info.interruptPrototype then return true end
    local uc = info.useCosts or ""
    if uc:find("ReactionActionPoint", 1, true) then return true end
    if not uc:find("ActionPoint", 1, true) then return true end
    return false
end

-- 注意：BG3SE 的实体子对象有生命周期限制，整个法术书遍历必须放在同一个 pcall/闭包里，
-- 不能把 ent.SpellBook 取出来再用。
local function bookSpellNames(guid)
    local names = {}
    pcall(function()
        local ent = Ext.Entity.Get(guid)
        if not ent or not ent.SpellBook then return end
        local spells = ent.SpellBook.Spells
        if not spells then return end
        for i = 1, #spells do
            local entry = spells[i]
            if entry then
                local name = nil
                local okId, id = pcall(function() return entry.Id end)
                if okId and id then
                    local okP, proto = pcall(function() return id.Prototype end)
                    if okP and type(proto) == "string" and proto ~= "" then name = proto end
                end
                if name then names[#names + 1] = name end
            end
        end
    end)
    return names
end

local function randomKnownSpell(guid)
    local names = bookSpellNames(guid)
    local pool, seen = {}, {}
    local blacklist = buildReactionBlacklist()
    for _, name in ipairs(names) do
        if not seen[name] then
            seen[name] = true
            local info = spellInfo(name)
            if info and (info.level or 0) >= 1 and not info.ritual and not info.container
                and CASTABLE[info.kind or ""]
                and not isReactionSpell(name, info, blacklist) then
                pool[#pool + 1] = { name = name, level = info.level, icon = info.icon }
            end
        end
    end
    if #pool == 0 then return nil, #names end
    return pool[math.random(#pool)], #names, #pool
end

-- 免费版法术：复制原法术，把 UseCosts 换成 0 动作（不耗法术位/动作/附赠）
local function freeSpellStat(name)
    local cached = freeCache[name]
    if cached then return cached end
    uid = uid + 1
    local fname = "SCR_CHAOS_B_" .. tostring(uid)
    local ok = pcall(function()
        local st = Ext.Stats.Create(fname, "SpellData", name)
        st.UseCosts = "ActionPoint:0"
        st:Sync()
    end)
    if not ok then return nil end
    freeCache[name] = fname
    return fname
end

-- 状态 C：复制模板，把图标换成抽到的法术的图标
local function visibleStatusStat(name, icon)
    local cached = visCache[name]
    if cached then return cached end
    uid = uid + 1
    local vname = "SCR_CHAOS_C_" .. tostring(uid)
    local ok = pcall(function()
        local st = Ext.Stats.Create(vname, "StatusData", C_TEMPLATE)
        if icon and icon ~= "" and icon ~= "nil" then st.Icon = icon end
        st:Sync()
    end)
    if not ok then return nil end
    visCache[name] = vname
    return vname
end

local function cleanup(guid, why)
    local a = active[guid]
    if not a then return end
    active[guid] = nil
    pcall(Osi.RemoveSpell, guid, a.free)
    pcall(Osi.RemoveStatus, guid, a.vis)
    pcall(Osi.RemoveStatus, guid, PAUSE)
    log("end (" .. tostring(why) .. ") spell=" .. tostring(a.spell))
end

local function grant(character, why)
    local guid = SC.NormCharId(character)
    if not guid then return end
    if not hasPassive(guid, PASSIVE) then return end
    if active[guid] then
        log("skip (already active) " .. shortGuid(guid))
        return
    end
    local pick, bookN, poolN = randomKnownSpell(guid)
    if not pick then
        log("no castable >=1 spell in pool (book=" .. tostring(bookN) .. ")")
        return
    end
    local free = freeSpellStat(pick.name)
    local vis = visibleStatusStat(pick.name, pick.icon)
    if not free or not vis then
        log("stat create failed for " .. tostring(pick.name))
        return
    end
    pcall(Osi.ApplyStatus, guid, PAUSE, 1)
    pcall(Osi.ApplyStatus, guid, vis, 1)
    local okSpell = pcall(Osi.AddSpell, guid, free, 1, 1)
    active[guid] = { free = free, vis = vis, spell = pick.name }
    trigSeq = trigSeq + 1
    log("grant #" .. tostring(trigSeq) .. " (" .. tostring(why) .. ")"
        .. " caster=" .. shortGuid(guid)
        .. " picked=" .. tostring(pick.name)
        .. " lv=" .. tostring(pick.level) .. " pool=" .. tostring(poolN)
        .. "/" .. tostring(bookN) .. " free=" .. tostring(free)
        .. " addSpell=" .. tostring(okSpell))

end

-- 反应偏好锁定：数据里没有“不可询问”的字段，所以脚本强制把「混沌浪潮·反制」
-- 的偏好改成“自动、不问”。参照值取原版「攻击机会」（默认就是自动、不问）。
-- 偏好值是枚举对象（InterruptInteractionTypes(Enabled)），不能 tonumber。
local REF_INTERRUPT = "Interrupt_AttackOfOpportunity"
local prefLogged = {}

local function prefRaw(prefs, name)
    local ok, v = pcall(function() return prefs[name] end)
    if ok then return v end
    return nil
end

local function enforceInterruptPref(guid)
    pcall(function()
        local ent = Ext.Entity.Get(guid)
        if not ent then return end
        local comp = ent.InterruptPreferences
        local prefs = comp and comp.Preferences
        if not prefs then return end
        local oursRaw = prefRaw(prefs, INTERRUPT)
        local refRaw = prefRaw(prefs, REF_INTERRUPT)
        if oursRaw == nil or refRaw == nil then return end
        if tostring(oursRaw) ~= tostring(refRaw) then
            local okSet = pcall(function() prefs[INTERRUPT] = refRaw end)
            log("pref force: " .. tostring(oursRaw) .. " -> " .. tostring(refRaw)
                .. " ok=" .. tostring(okSet))
        end
    end)
end

function SC.Chaos.Install()
    if SC.Chaos.installed then return end
    SC.Chaos.installed = true

    -- 成功分支挂隐藏标记 → 发状态 C + 随机法术（失败分支不挂，什么都不做）
    pcall(function()
        Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(obj, status)
            if tostring(status) ~= GRANT then return end
            local g = SC.NormCharId(obj)
            pcall(Osi.RemoveStatus, obj, GRANT)
            if g then
                local ok, err = pcall(grant, g, "success marker")
                if not ok then log("grant error " .. tostring(err)) end
            end
        end)
    end)

    -- 状态 C / PAUSE 被移除（回合结束、驱散等）→ 清理免费法术
    pcall(function()
        Ext.Osiris.RegisterListener("StatusRemoved", 4, "after", function(obj, status)
            local guid = SC.NormCharId(obj)
            if not guid then return end
            local a = active[guid]
            if not a then return end
            if status == a.vis or status == PAUSE then
                cleanup(guid, "status removed")
            end
        end)
    end)

    -- 兜底：回合结束时清理
    pcall(function()
        Ext.Osiris.RegisterListener("TurnEnded", 1, "after", function(obj)
            local guid = SC.NormCharId(obj)
            if guid and active[guid] then cleanup(guid, "turn ended") end
        end)
    end)

    -- 免费法术只允许放一次：成功施放（CastedSpell）后 0.5 秒收回 C 与技能
    pcall(function()
        Ext.Osiris.RegisterListener("CastedSpell", 5, "after", function(caster, spell)
            local g = SC.NormCharId(caster)
            if not g then return end
            local a = active[g]
            if a and a.free == tostring(spell) then
                Ext.Timer.WaitFor(500, function()
                    if active[g] and active[g].free == tostring(spell) then
                        cleanup(g, "free spell used")
                    end
                end)
            end
        end)
    end)

    -- 每 2 秒：谁拿到 #10，就强制反应偏好为“自动、不问”
    local function prefCheck()
        pcall(function()
            local members = SC.PartyMembers and SC.PartyMembers() or {}
            for _, guid in ipairs(members) do
                if hasPassive(guid, PASSIVE) then enforceInterruptPref(guid) end
            end
        end)
        Ext.Timer.WaitFor(2000, prefCheck)
    end
    Ext.Timer.WaitFor(2000, prefCheck)

    log("installed (#10; interrupt=" .. INTERRUPT .. ")")
end

return SC.Chaos
