-- SalvageCrucible P1b rewards: 奖励技能发放 / 使用 / 移除 + 结算。
--
-- 关键教训（P1a 实测）：
--  * Osi.HasSpell 不可靠（刚授予时返回 0，移除后也可能仍返回 1），
--    上一版用它当「要不要移除」的开关，导致灵液技能偶发删不掉。
--    本版一律无条件 RemoveSpell（对不存在的技能是空操作），并做一次
--    延迟复扫；只用 HasSpell 写日志，不做逻辑判断。
--  * RemoveSpell 可能延迟到帧末生效，所以「先清空 → 400ms 后发放」两段式，
--    避免同一帧里清空把刚发的技能一起带走。
--  * 每次转换用 gen 递增做代次标记：过期的延迟任务靠 gen 判断自动作废。
SC = SC or {}
SC.Rewards = SC.Rewards or {}

local C = SC.Consts

local RARITY_NONE = "\230\151\160"   -- "无"（UTF-8），源数据里表示无稀有度

-- ---------------------------------------------------------------------------
-- skill bookkeeping
-- ---------------------------------------------------------------------------
function SC.Rewards.Present(guid)
    local t = {}
    for _, sk in ipairs(SC.REWARD_SKILLS) do
        local ok, v = pcall(Osi.HasSpell, guid, sk)
        if ok and tonumber(v) == 1 then t[#t + 1] = sk end
    end
    return t
end

-- 诊断用：从 ECS 的 SpellBook 里读技能列表。
-- 原因：Osi.HasSpell 实测不可靠（P1b 里奖励技能明明挂上了、HasSpell 全返回 0，
-- 结算后已移除却仍返回 1），所以它只写日志，真正的判断看这里的 ECS 数据。
function SC.Rewards.SpellBookDump(guid)
    local ok, ent = pcall(Ext.Entity.Get, guid)
    if not ok or not ent then return "no-entity" end
    local okB, book = pcall(function() return ent.SpellBook end)
    if not okB or book == nil then return "no-spellbook" end
    local fields = {}
    for _, key in ipairs({ "Spells", "SpellList", "KnownSpells", "PreparedSpells" }) do
        local okK, v = pcall(function() return book[key] end)
        if okK and v ~= nil then
            local n = 0
            local sample = {}
            for _, s in pairs(v) do
                n = n + 1
                if n <= 3 then
                    local okId, id = pcall(function() return s.SpellId end)
                    if not okId or id == nil then
                        okId, id = pcall(function() return s.Value end)
                    end
                    sample[#sample + 1] = tostring(okId and id or s)
                end
            end
            fields[#fields + 1] = key .. "=" .. tostring(n) .. "[" .. table.concat(sample, "|") .. "]"
        end
    end
    if #fields == 0 then return "no-known-fields" end
    return table.concat(fields, " ")
end

local removeFailed = false

local function removePass(guid)
    for _, sk in ipairs(SC.REWARD_SKILLS) do
        local ok, err = pcall(Osi.RemoveSpell, guid, sk, 1)
        if not ok then
            local ok2, err2 = pcall(Osi.RemoveSpell, guid, sk, 1, 1)
            if not ok2 and not removeFailed then
                removeFailed = true
                SC.Log("removePass failed: " .. tostring(sk) .. " " .. tostring(err)
                    .. " / " .. tostring(err2))
            end
        end
    end
end

local function charGen(guid)
    local st = SC.State.MEM.state
    local c = st and st.chars and st.chars[guid]
    return c and tonumber(c.gen) or nil
end

-- Unconditionally strip every reward skill, then re-strip once shortly after
-- (RemoveSpell is applied at end of frame on some builds). The delayed pass is
-- skipped when another conversion has started in the meantime.
function SC.Rewards.RemoveSkills(guid, gen, why)
    if not guid then return end
    removePass(guid)
    local want = tonumber(gen) or charGen(guid)
    SC.Log("sweep reward skills why=" .. tostring(why) .. " gen=" .. tostring(want))
    Ext.Timer.WaitFor(120, function()
        local now = charGen(guid)
        if want ~= nil and now ~= nil and now ~= want then
            SC.Log("sweep delayed skipped (gen " .. tostring(now) .. " ~= " .. tostring(want) .. ")")
            return
        end
        removePass(guid)
        local left = SC.Rewards.Present(guid)
        SC.Log("sweep delayed done left=" .. table.concat(left, ","))
        SC.SaveLog()
    end)
end

-- ---------------------------------------------------------------------------
-- item grants
-- ---------------------------------------------------------------------------
local function giveItems(tpl, guid, qty)
    local made = 0
    for _ = 1, math.max(1, qty) do
        local item = SC.CreateItemAtInventory(tpl, guid)
        if item then made = made + 1 end
    end
    return made
end

local function settleMaterial(guid, tier)
    -- 设计 §5.1：材料池只有两类，各 50%：营地补给 / 炼金材料；
    -- 先抽类，再在类内等概率抽 1 条，最后按 §4.4 给同款 N 份。
    local supplies = SC.Pools.supplies or {}
    local alchemy = SC.Pools.alchemy or {}
    local kind, entry
    if math.random(2) == 2 and #alchemy > 0 then
        kind = "alchemy"
        entry = alchemy[math.random(#alchemy)]
    elseif #supplies > 0 then
        entry = supplies[math.random(#supplies)]
        kind = entry.kind or "food"
    elseif #alchemy > 0 then
        -- 营地补给池为空（不应发生）：退回炼金材料，避免整抽落空
        SC.Log("settle material: supplies empty, fallback to alchemy")
        kind = "alchemy"
        entry = alchemy[math.random(#alchemy)]
    else
        SC.Log("settle material: empty pool")
        return 0
    end
    local qty, cap
    if kind == "pack" then
        qty = C.QTY.pack + tier
        cap = C.QTY_CAP.pack
    elseif kind == "alchemy" then
        qty = C.QTY.herbMul * (C.QTY.herbBase + tier)
        cap = C.QTY_CAP.herb
    else
        qty = C.QTY.food + tier
        cap = C.QTY_CAP.food
    end
    qty = math.min(qty, cap)
    local made = giveItems(entry.tpl, guid, qty)
    SC.Log("settle material kind=" .. tostring(kind) .. " stat=" .. tostring(entry.stat)
        .. " x=" .. tostring(made) .. "/" .. tostring(qty))
    return made
end

-- 消耗品池过滤（设计 §5.2）：排除戏法与 1 环卷轴（cat=="scroll" 且 lvl<2）。
-- mod 子池条目没有 lvl 字段：不崩、保留，并只记一次日志（MCM 默认关闭，不影响原版池）。
local noLvlLogged = {}
local function consumableAllowed(e)
    local lvl = tonumber(e.lvl)
    if lvl == nil then
        local stat = tostring(e.stat)
        if not noLvlLogged[stat] then
            noLvlLogged[stat] = true
            SC.Log("mod consumable without lvl: " .. stat)
        end
        return true
    end
    if e.cat == "scroll" and lvl < 2 then return false end
    return true
end

local function settleConsumable(guid, tier)
    local rarity = SC.RarityRoll()
    local modPool = (SC.ModConsumables and SC.ModConsumables.List()) or {}
    local pool = {}
    for _, e in ipairs(SC.Pools.consumables) do
        if consumableAllowed(e) then pool[#pool + 1] = e end
    end
    for _, e in ipairs(modPool) do
        if consumableAllowed(e) then pool[#pool + 1] = e end
    end
    local function collect(want)
        local list = {}
        for _, e in ipairs(pool) do
            local r = e.rarity
            if r == nil or r == "" or r == RARITY_NONE then r = "Common" end
            if r == want then list[#list + 1] = e end
        end
        return list
    end
    local list = collect(rarity)
    if #list == 0 then
        rarity = "Common"
        list = collect(rarity)
    end
    if #list == 0 then
        SC.Log("settle consumable: empty pool")
        return 0
    end
    local entry = list[math.random(#list)]
    local qty = math.min(C.QTY.consumable + (C.QTY.consumableStep or 1) * tier,
        C.QTY_CAP.consumable)
    local made = giveItems(entry.tpl, guid, qty)
    SC.Log("settle consumable " .. tostring(entry.stat) .. " " .. tostring(rarity)
        .. " x" .. tostring(made) .. "/" .. tostring(qty))
    return made
end

local function settleLiquid(guid)
    local made = giveItems(SC.LIQ_TPL, guid, 1)
    SC.Log("settle liquid x" .. tostring(made))
    return made
end

local function settleEssence(guid, tier)
    local tpl = SC.CONC_TPL[tier]
    if not tpl then return 0 end
    local made = giveItems(tpl, guid, 1)
    SC.Log("settle essence " .. tostring(tier) .. " x" .. tostring(made))
    return made
end

-- ---------------------------------------------------------------------------
-- 使用奖励技能（marker 状态到达）
-- ---------------------------------------------------------------------------
function SC.Rewards.OnRewardMarker(guid, status)
    local info = SC.REWARD_MARKERS[status]
    if not info then return end
    guid = SC.NormCharId(guid)
    if not guid then return end
    pcall(Osi.RemoveStatus, guid, status)

    local state = SC.State.Load()
    local char = SC.State.Char(state, guid)
    if not char then return end

    if not char.rewards then
        -- 旧存档/旧版本残留的技能：不给奖励，但清掉技能
        SC.Log("reward marker but no pending rewards -> cleanup")
        SC.Rewards.RemoveSkills(guid, char.gen, "no-pending")
        SC.State.Save(state)
        SC.SaveLog()
        return
    end

    -- 设计 §2：材料/消耗品奖励技能仅营地内、战斗外可用；灵液/原液不限
    if info.kind == "material" or info.kind == "consumable" then
        local okC, inCombat = pcall(Osi.IsInCombat, guid)
        if okC and tonumber(inCombat) == 1 then
            SC.Log("reward use rejected: in combat")
            SC.Alert(guid, SC.Loca.notif_combat)
            SC.SaveLog()
            return
        end
    end

    local tier = tonumber(char.rewards.tier) or 0
    SC.Log("settle reward kind=" .. tostring(info.kind) .. " tier=" .. tostring(info.tier)
        .. " v-tier=" .. tostring(tier))

    local made = 0
    local ok, err = pcall(function()
        if info.kind == "material" then
            made = settleMaterial(guid, tier)
        elseif info.kind == "consumable" then
            made = settleConsumable(guid, tier)
        elseif info.kind == "liquid" then
            made = settleLiquid(guid)
        elseif info.kind == "permanent" then
            made = settleEssence(guid, info.tier)
        end
    end)
    if not ok then
        SC.Log("settle error: " .. tostring(err))
    end
    local label = "材料"
    if info.kind == "consumable" then label = "消耗品"
    elseif info.kind == "liquid" then label = "熔炉灵液"
    elseif info.kind == "permanent" then
        label = "熔炉原液（" ..
            (info.tier == "gold" and "金" or (info.tier == "purple" and "紫" or "蓝")) .. "）"
    end

    -- 使用 1 个技能后，本次转换的其余奖励技能立即移除（设计 §3.6）
    SC.Rewards.RemoveSkills(guid, char.gen, "settled")
    char.rewards = nil
    SC.Persist.SetTier(guid, nil)
    SC.State.Save(state)
    SC.Log("reward settled: " .. label .. " x" .. tostring(made))
    SC.SaveLog()
end

-- ---------------------------------------------------------------------------
-- 发放（转换流程第二阶段调用）
-- ---------------------------------------------------------------------------
function SC.Rewards.GrantSkills(state, guid, gen, tier, results, skills)
    local char = SC.State.Char(state, guid)
    if not char then return end
    local granted = {}
    for _, sk in ipairs(skills) do
        local ok = pcall(Osi.AddSpell, guid, sk, 1, 1)
        SC.Log("grant " .. tostring(sk) .. " ok=" .. tostring(ok))
        if ok then granted[#granted + 1] = sk end
    end
    char.gen = gen
    if #granted > 0 then
        SC.Persist.SetTier(guid, tier)
    else
        SC.Persist.SetTier(guid, nil)
    end
    if #granted == 0 then
        -- 3 抽全大失败 / 全部发放失败：没有待领奖励，不能留空的 rewards 记录
        char.rewards = nil
    else
        char.rewards = {
            gen = gen,
            tier = tier,
            results = results,
            skills = granted,
        }
    end
    SC.State.Save(state)
    SC.Log("rewards stored skills=" .. table.concat(granted, ",")
        .. " present=" .. table.concat(SC.Rewards.Present(guid), ","))
    SC.SaveLog()
end

-- ---------------------------------------------------------------------------
-- 长休
-- ---------------------------------------------------------------------------
function SC.Rewards.OnLongRest(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local state = SC.State.Load()
    local char = SC.State.Char(state, guid)
    if not char then return end
    SC.Log("long rest: " .. guid .. " used was " .. tostring(char.used))
    char.gen = (tonumber(char.gen) or 0) + 1
    SC.Rewards.RemoveSkills(guid, char.gen, "long-rest")
    char.rewards = nil
    SC.Persist.SetTier(guid, nil)
    SC.Persist.SetUsed(guid, 0)
    char.used = 0
    SC.State.Save(state)
    SC.SaveLog()
end

return SC.Rewards
