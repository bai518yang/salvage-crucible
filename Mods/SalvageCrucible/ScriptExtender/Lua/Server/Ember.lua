-- 残火余温（设计 §5.4 #20）：击杀任意角色（敌人/队友/中立）时回复 5×层数 点生命。
--
-- 实现说明：SE 的 DealtDamage/DealDamage 事件实测不触发，所以改用 Osiris 的
-- `Died` 事件（角色死亡时一定触发），并尝试用 `KilledBy` 反查凶手。
-- 查不到凶手时退化为"给所有带该 buff 的队伍成员回血"（测试期可用，日志会标 fallback）。

SC.Ember = SC.Ember or {}

local HEAL_PER_STACK = 5
local RANGE_CHECK = false

local function hpOf(v)
    if v == nil then return nil end
    local ok, val = pcall(Osi.GetHitpoints, v)
    if ok and tonumber(val) then return tonumber(val) end
    local ok2, val2 = pcall(Osi.GetHitpoints, tostring(v))
    if ok2 and tonumber(val2) then return tonumber(val2) end
    return nil
end

local function emberLevel(guid)
    for _, design in ipairs((SC.Perms or {}).blue or {}) do
        if design.idx == 19 then
            local lv = 0
            for n = 1, #design.levels do
                local ok, v = pcall(Osi.HasPassive, guid, design.levels[n].id)
                if ok and tonumber(v) == 1 then lv = n end
            end
            return lv
        end
    end
    return 0
end

local function healBy(guid, amount)
    local okC, cur = pcall(Osi.GetHitpoints, guid)
    local okM, max = pcall(Osi.GetMaxHitpoints, guid)
    if not okC or not okM then return 0 end
    cur, max = tonumber(cur) or 0, tonumber(max) or 0
    if max <= 0 or cur <= 0 or cur >= max then return 0 end
    local new = math.min(max, cur + amount)
    if new <= cur then return 0 end
    pcall(Osi.SetHitpoints, guid, new)
    return new - cur
end

local function isCharacter(guid)
    if guid == nil then return false end
    local ok, v = pcall(Osi.IsCharacter, guid)
    if ok and v ~= nil then return tonumber(v) == 1 end
    return true
end

-- 队伍成员列表（用 Osiris 的 PartyMembers 查询；失败则为空）
local function partyMembers()
    local out = {}
    local ok, a, b, c, d = pcall(function()
        return Osi.GetPartyMembers()
    end)
    if ok then
        for _, v in ipairs({ a, b, c, d }) do
            if type(v) == "string" and v ~= "" then out[#out + 1] = v end
        end
    end
    local host = Osi.GetHostCharacter()
    if host and host ~= "" then
        local found = false
        for _, g in ipairs(out) do if g == host then found = true end end
        if not found then out[#out + 1] = host end
    end
    return out
end

-- 凶手判定：官方事件 KilledBy(_Defender, _AttackerOwner, _Attacker, _StoryActionID)
-- 优先用 _Attacker（召唤物则是 _AttackerOwner）
local function pickKiller(attackerOwner, attacker)
    if attacker and attacker ~= "" then return attacker end
    if attackerOwner and attackerOwner ~= "" then return attackerOwner end
    return nil
end

function SC.Ember.Install()
    if SC.Ember.installed then return end
    SC.Ember.installed = true

    local ok, err = pcall(Ext.Osiris.RegisterListener, "KilledBy", 4, "after",
        function(defender, attackerOwner, attacker, storyActionId)
            if not isCharacter(defender) then return end
            local killer = pickKiller(attackerOwner, attacker)
            SC.Log("ember: KilledBy defender=" .. tostring(defender)
                .. " attackerOwner=" .. tostring(attackerOwner)
                .. " attacker=" .. tostring(attacker)
                .. " -> killer=" .. tostring(killer))
            SC.SaveLog()
            if not killer then return end
            local lv = emberLevel(killer)
            if lv <= 0 then return end
            local healed = healBy(killer, HEAL_PER_STACK * lv)
            SC.Log("ember: heal killer lv=" .. tostring(lv) .. " healed=" .. tostring(healed))
            SC.SaveLog()
        end)

    SC.Log("Ember: KilledBy listener ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    SC.SaveLog()
end
