-- 猎人直觉（设计 §5.4 #13，2026-11-30 重做）
--
-- 规则：
--   * 持有者等级 X（1-4）；非法术攻击命中角色时，给目标叠 1 层「猎印」（上限 X）。
--   * 每层使**该持有者**对目标的非法术攻击伤害 +2（上限 5 层 = +10）；命中当次的新层也生效。
--   * 多个持有者各自独立：每个队伍槽位一套状态（SCR_HUNT_S<slot> 可见叠层，
--     SCR_AIM_S<slot>_<level> 隐藏层级判定）。
--   * 目标头像下显示「猎印」图标；图标数字 = 层数（StackType Additive + MaxAmount）；
--     悬停描述在运行时写成“由 <角色名> 施加”，用来显示归属。
--
-- 实现要点：
--   * 伤害不是被动 Boosts，而是命中时用 Osi.ApplyDamage 直接补一段同类型伤害，
--     数值 = 当前层数 × 2（叠层那一下用新层数）；叠满 5 层后每次命中 +10。
--   * 状态施加是帧末生效，所以“叠层那一下”的伤害直接按新层数补，等价于
--     “先上 debuff，再按最新层数结算伤害”。
SC = SC or {}
SC.Hunter = SC.Hunter or {}

local DESIGN_IDX = 13
local SLOTS = 8
local HUNT_STATUS = "SCR_HUNT_S%d_%d"
local AIM_STATUS = "SCR_AIM_S%d_%d"

local slotOf = {}      -- guid -> slot (1..8)
local slotOwner = {}   -- slot -> guid
local seenHit = {}     -- "storyId|target" -> true（同一次攻击只叠 1 层）

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function hasStatus(guid, id)
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and v ~= nil then return tonumber(v) == 1 end
    local ok2, v2 = pcall(Osi.HasAppliedStatus, guid, id)
    return ok2 and tonumber(v2) == 1
end

local function hunterLevel(guid)
    local design = SC.DesignByIdx(DESIGN_IDX)
    if not design then return 0 end
    return SC.PermDraw and SC.PermDraw.OwnedLevel(guid, design) or 0
end

-- 稳定的队伍槽位：先到先得，不同角色不会共用同一套状态
local function slotFor(guid)
    local s = slotOf[guid]
    if s and slotOwner[s] == guid then return s end
    for i = 1, SLOTS do
        if slotOwner[i] == nil or slotOwner[i] == guid then
            slotOf[guid] = i
            slotOwner[i] = guid
            return i
        end
    end
    -- 超过 8 人：用 GUID 哈希兜底（会共用槽位，设计要求上限 8）
    local seed = tonumber(guid:sub(1, 2), 16) or 1
    slotOf[guid] = (seed % SLOTS) + 1
    return slotOf[guid]
end

local function descHandle(slot, lv)
    local h = SC.Perms and SC.Perms.hunter and SC.Perms.hunter.desc
    local row = h and h[slot]
    return row and row[lv] or nil
end

local function charName(guid)
    -- 角色 DisplayName 组件里是真正的 loca 句柄；优先走这条
    local okH, h = pcall(function()
        return Ext.Entity.Get(guid).DisplayName.NameKey.Handle.Handle
    end)
    if okH and type(h) == "string" and h ~= "" then
        local n = SC.Text(h, h)
        if type(n) == "string" and n ~= "" and n ~= h then return n end
    end
    local ok, name = pcall(Osi.GetDisplayName, guid)
    if ok and type(name) == "string" and name ~= "" then
        local n = SC.Text(name, name)
        if type(n) == "string" and n ~= "" then return n end
    end
    return "未知"
end

-- tooltip：LV X，<角色名>，非法术攻击额外造成 X 点伤害（不显示“赋予者”三个字）
local function refreshName(slot, guid, lv)
    local h = descHandle(slot, lv)
    if not h or not guid then return end
    local text = "LV " .. tostring(lv) .. "，" .. charName(guid)
        .. "，非法术攻击额外造成 " .. tostring(lv * 2) .. " 点伤害"
    pcall(Ext.Loca.UpdateTranslatedString, h, text)
end

-- 当前层数（目标身上属于该槽位的隐藏层级状态）
local MAX_MARK = 5

local function markLevel(target, slot)
    local lv = 0
    for n = 1, MAX_MARK do
        if hasStatus(target, AIM_STATUS:format(slot, n)) then lv = n end
    end
    return lv
end

local function guidOf(h)
    if not h then return nil end
    local ok, u = pcall(function() return h:GetComponent("Uuid").EntityUuid end)
    if ok and u then return tostring(u) end
    local ok2, u2 = pcall(function() return h.Uuid.EntityUuid end)
    if ok2 and u2 then return tostring(u2) end
    return nil
end

local function isNonSpellAttack(hit, spell)
    local st = nil
    pcall(function() st = tostring(hit.SpellAttackType) end)
    if st and st ~= "" and st ~= "None" then
        if st:find("SpellAttack", 1, true) then return false end
        if st:find("WeaponAttack", 1, true) or st:find("UnarmedAttack", 1, true) then
            return true
        end
    end
    -- 兜底：武器命中（部分攻击 SpellAttackType 读不到）
    local hw = nil
    pcall(function() hw = tostring(hit.HitWith) end)
    if hw == "Weapon" then return true end
    local throwing = nil
    pcall(function() throwing = hit.Throwing end)
    if throwing ~= nil then return true end
    -- 附赠投掷没有 SpellRoll / SpellAttackType
    if spell == "Throw_FrenziedThrow" then return true end
    return false
end

local DAMAGE_TYPES = {
    Acid = true, Bludgeoning = true, Cold = true, Fire = true, Force = true,
    Lightning = true, Necrotic = true, Piercing = true, Poison = true,
    Psychic = true, Radiant = true, Slashing = true, Thunder = true,
}

local function damageTypeOf(hit)
    local t = nil
    pcall(function() t = tostring(hit.DamageType) end)
    if t and DAMAGE_TYPES[t] then return t end
    pcall(function() t = tostring(hit.DamageList[1].DamageType) end)
    if t and DAMAGE_TYPES[t] then return t end
    return "Bludgeoning"
end

local function onDealDamage(e)
    if not e then return end
    local caster = guidOf(e.Caster)
    local target = guidOf(e.Target)
    if not caster or not target then return end
    local lvl = hunterLevel(caster)
    if lvl <= 0 then return end
    local okC, isChar = pcall(Osi.IsCharacter, target)
    if not (okC and tonumber(isChar) == 1) then return end

    local hit = e.Hit
    local spell = nil
    pcall(function() spell = tostring(hit.SpellId) end)
    if not isNonSpellAttack(hit or {}, spell) then
        SC.Log("hunter: skip non-attack spell=" .. tostring(spell))
        return
    end

    local sid = nil
    pcall(function() sid = e.StoryActionId end)
    if not sid or sid == 0 then pcall(function() sid = hit.StoryActionId end) end
    if not sid or sid == 0 then
        sid = "t" .. tostring(SC.Server and SC.Server.ticks or 0)
    end
    local key = tostring(sid) .. "|" .. target
    if seenHit[key] then return end
    seenHit[key] = true
    if not seenHit.__clean then
        seenHit.__clean = true
        Ext.Timer.WaitFor(3000, function()
            seenHit = {}
            SC.Hunter.seen = seenHit
        end)
    end

    local slot = slotFor(caster)
    local cur = markLevel(target, slot)
    local newLv = cur < lvl and (cur + 1) or cur
    if cur < lvl then
        -- 叠层（状态帧末生效：先摘旧层再上新的）
        if cur > 0 then
            pcall(Osi.RemoveStatus, target, AIM_STATUS:format(slot, cur))
            pcall(Osi.RemoveStatus, target, HUNT_STATUS:format(slot, cur))
        end
        refreshName(slot, caster, newLv)
        pcall(Osi.ApplyStatus, target, AIM_STATUS:format(slot, newLv), -1, 1, caster)
        -- 可见状态：名字统一「猎印」，tooltip 描述显示 LV 与赋予角色
        pcall(Osi.ApplyStatus, target, HUNT_STATUS:format(slot, newLv), -1, 1, caster)
    end
    -- 伤害加成（设计 §5.4 #13「角色对该目标的攻击伤害 +1/层」）：
    -- 每次命中都按**当前层数**结算，叠满后每次仍是 +lvl（不再只补叠层那一下）。
    local dtype = damageTypeOf(hit or {})
    pcall(Osi.ApplyDamage, target, newLv * 2, dtype, caster)
    SC.Log("hunter: mark slot=" .. slot .. " " .. tostring(newLv) .. "/" .. lvl
        .. (cur < lvl and "" or " (full)")
        .. " dtype=" .. tostring(dtype) .. " caster=" .. caster .. " target=" .. target)
    SC.SaveLog()
end

function SC.Hunter.Install()
    local ok, err = pcall(function()
        Ext.Events.DealDamage:Subscribe(function(e)
            local ok2, err2 = pcall(onDealDamage, e)
            if not ok2 then SC.Log("hunter: handler error " .. tostring(err2)) end
        end)
    end)
    SC.Log("hunter: install DealDamage ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
end

return SC.Hunter
