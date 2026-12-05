-- SalvageCrucible P1b core: 熔炉行囊 / 熔炉献祭 / 估值 / 3 抽 / 发技能。
SC = SC or {}
SC.Crucible = SC.Crucible or {}

local C = SC.Consts
local DRAW_COOLDOWN = 1500   -- ms，防止连点导致一次施法结算两次

SC.Crucible.busy = SC.Crucible.busy or {}
SC.Crucible.replaced = SC.Crucible.replaced or {}

-- ---------------------------------------------------------------------------
-- inventory helpers
-- ---------------------------------------------------------------------------
local function entityOf(guid)
    local ok, ent = pcall(Ext.Entity.Get, guid)
    if ok then return ent end
    return nil
end

local function scanInventory(ownerGuid)
    local res = {}
    local ent = entityOf(ownerGuid)
    if not ent then return res end
    local ok, invOwner = pcall(function() return ent.InventoryOwner end)
    if not ok or not invOwner then return res end
    local invs = invOwner.Inventories
    if not invs then return res end
    for i = 1, #invs do
        local okC, cont = pcall(function() return invs[i].InventoryContainer end)
        if okC and cont and cont.Items then
            for _, itemObj in pairs(cont.Items) do
                local okI, item = pcall(function() return itemObj.Item end)
                if okI and item then
                    local okU, uuid = pcall(function() return item.Uuid.EntityUuid end)
                    if okU and uuid then
                        res[#res + 1] = { entity = item, uuid = uuid }
                    end
                end
            end
        end
    end
    return res
end

local function scanContainer(bagEntity)
    local res = {}
    if not bagEntity then return res end
    local ok, invOwner = pcall(function() return bagEntity.InventoryOwner end)
    if not ok or not invOwner then return res end
    local okI, invs = pcall(function() return invOwner.Inventories end)
    if not okI or not invs then return res end
    for i = 1, #invs do
        local okC, cont = pcall(function() return invs[i].InventoryContainer end)
        if okC and cont and cont.Items then
            for _, itemObj in pairs(cont.Items) do
                local okIt, item = pcall(function() return itemObj.Item end)
                if okIt and item then
                    local okU, uuid = pcall(function() return item.Uuid.EntityUuid end)
                    if okU and uuid then
                        res[#res + 1] = { entity = item, uuid = uuid }
                    end
                end
            end
        end
    end
    return res
end

local function describe(item)
    local d = { uuid = item.uuid, entity = item.entity }
    d.tpl = SC.TplOf(item.uuid)
    d.handle = SC.GetItemNameHandle(item.entity)
    return d
end

function SC.Crucible.ScanItems(ownerGuid)
    local out = {}
    for _, it in ipairs(scanInventory(ownerGuid)) do
        out[#out + 1] = describe(it)
    end
    return out
end

function SC.Crucible.ReadBagItems(bag)
    local out = {}
    if not bag then return out end
    local ent = bag.entity
    if not ent and bag.uuid then ent = entityOf(bag.uuid) end
    if not ent then return out end
    for _, it in ipairs(scanContainer(ent)) do
        out[#out + 1] = describe(it)
    end
    return out
end

local function isBagCandidate(it, preferredUuid)
    if it.tpl == SC.BAG_TPL then return true end
    if preferredUuid and it.uuid == preferredUuid then return true end
    if it.handle and it.handle == SC.Loca.bag_name then return true end
    return false
end

function SC.Crucible.IsEssenceItem(it)
    if not it then return false end
    if it.tpl and SC.CONC_SET[it.tpl] then return true end
    if it.handle then
        return it.handle == SC.Loca.conc_gold_name
            or it.handle == SC.Loca.conc_purple_name
            or it.handle == SC.Loca.conc_blue_name
    end
    return false
end

-- Find the crucible bag in a character inventory.
-- Order: remembered guid -> custom template -> loca display name.
function SC.Crucible.FindBag(characterGuid, preferredUuid)
    local items = SC.Crucible.ScanItems(characterGuid)
    local logNames = {}
    for _, it in ipairs(items) do
        logNames[#logNames + 1] = tostring(it.handle) .. "/" .. tostring(it.tpl)
        if preferredUuid and it.uuid == preferredUuid then
            return it
        end
    end
    for _, it in ipairs(items) do
        if it.tpl == SC.BAG_TPL then return it end
    end
    for _, it in ipairs(items) do
        if it.handle and it.handle == SC.Loca.bag_name then return it end
    end
    SC.Log("FindBag: none; items=" .. tostring(#items) .. " " .. table.concat(logNames, " | "))
    return nil
end

-- Keep exactly one bag; move contents of duplicates to the character, delete them.
-- 关键：候选本身就已经是"我们的行囊"（模板/名字/记忆 guid 三选一命中），
-- 所以只要拿到候选就必须留一个，绝不能因为"空袋"把它们全删了再新建
-- （P1b 实测：每次 setup 都删旧建新，行囊反复消失，玩家没法往里放东西）。
function SC.Crucible.CleanupBags(characterGuid, preferredUuid)
    local items = SC.Crucible.ScanItems(characterGuid)
    local bags = {}
    for _, it in ipairs(items) do
        if isBagCandidate(it, preferredUuid) then bags[#bags + 1] = it end
    end
    if #bags == 0 then return nil end

    local keep
    for _, b in ipairs(bags) do
        if preferredUuid and b.uuid == preferredUuid then
            keep = b
            break
        end
    end
    if not keep then
        for _, b in ipairs(bags) do
            if #SC.Crucible.ReadBagItems(b) > 0 then
                keep = b
                break
            end
        end
    end
    if not keep then keep = bags[1] end
    if not keep then
        for _, b in ipairs(bags) do
            pcall(Osi.RequestDelete, b.uuid)
        end
        SC.Log("CleanupBags: removed " .. tostring(#bags) .. " unusable bags")
        return nil
    end

    local removed, moved = 0, 0
    for _, b in ipairs(bags) do
        if b.uuid ~= keep.uuid then
            for _, item in ipairs(SC.Crucible.ReadBagItems(b)) do
                local ok = pcall(Osi.ToInventory, item.uuid, characterGuid, 1, 1, 0)
                if not ok then ok = pcall(Osi.ToInventory, item.uuid, characterGuid, 1, 1) end
                if ok then moved = moved + 1 end
            end
            pcall(Osi.RequestDelete, b.uuid)
            removed = removed + 1
        end
    end
    if removed > 0 or moved > 0 then
        SC.Log("CleanupBags: kept=" .. tostring(keep.uuid) .. " removed=" .. tostring(removed)
            .. " movedItems=" .. tostring(moved))
    end
    return keep
end

-- ---------------------------------------------------------------------------
-- setup: bag + sacrifice spell (idempotent, safe to run every session)
-- ---------------------------------------------------------------------------
local function createBag(characterGuid, tplName)
    local tpl = tplName
    local okTpl, tplObj = pcall(Ext.Template.GetRootTemplate, tpl)
    if not okTpl or tplObj == nil then
        SC.Log("setup: template missing " .. tostring(tpl))
        return nil
    end
    local item = SC.CreateItemAtInventory(tpl, characterGuid)
    SC.Log("setup: create bag " .. tostring(tpl) .. " item=" .. tostring(item))
    return item
end

function SC.Crucible.SetupChar(characterGuid, state)
    characterGuid = SC.NormCharId(characterGuid)
    if not characterGuid then return false end
    local char = SC.State.Char(state, characterGuid)
    if not char then return false end
    SC.Log("setup: " .. characterGuid)

    -- 0) 已初始化过（SCR_P_BAG 标记在）：只定位一次行囊 + 补献祭技能，
    --    不再合并重复行囊、不写状态快照、不做奖励技能清扫。
    --    行囊真的丢了 / 不能当容器用 → 落到下面的完整初始化（自愈）。
    if SC.Persist.BagMarked(characterGuid) then
        local found = SC.Crucible.FindBag(characterGuid, char.bag)
        local usable = found and (SC.IsContainer(found.uuid) ~= false)
        if usable then
            char.bag = found.uuid
            char.granted = true
            local okSpell = pcall(Osi.AddSpell, characterGuid, SC.SKILL.SACRIFICE, 1, 1)
            SC.Log("setup: light bag=" .. tostring(found.uuid)
                .. " isContainer=" .. tostring(SC.IsContainer(found.uuid))
                .. " spell=" .. tostring(okSpell))
            return true, true
        end
        SC.Log("setup: marked but bag unusable -> full setup (found="
            .. tostring(found and found.uuid or "nil") .. ")")
    end

    -- 1) 背包里已有的行囊（模板 / 显示名 / 记忆 guid 三条路都能认）
    local bag = SC.Crucible.CleanupBags(characterGuid, char.bag)
    if bag then
        char.bag = bag.uuid
    elseif char.bag then
        -- 2) 记忆里的 guid 本帧还没出现在扫描里：确认实体和容器能力后再信它
        local exists = SC.EntityExists(char.bag)
        local isC = SC.IsContainer(char.bag)
        if exists and isC ~= false then
            bag = { uuid = char.bag }
            SC.Log("setup: bag kept from state " .. tostring(char.bag)
                .. " isContainer=" .. tostring(isC))
        else
            SC.Log("setup: stored bag invalid -> dropping (exists=" .. tostring(exists)
                .. " isContainer=" .. tostring(isC) .. ")")
            char.bag = nil
        end
    end

    -- 2.5) 旧版本建的行囊（炼金口袋 / 旧实体）无法当容器用：
    --      首次（SCR_P_BAG 未标记）时把内容物退回背包、删掉，下面重建一个
    if bag then
        local isC = SC.IsContainer(bag.uuid)
        local tpl = bag.tpl or SC.TplOf(bag.uuid)
        if isC == false and not SC.Crucible.replaced[characterGuid] then
            SC.Crucible.replaced[characterGuid] = true
            SC.Log("setup: replacing bag " .. tostring(bag.uuid)
                .. " isContainer=" .. tostring(isC)
                .. " tpl=" .. tostring(tpl) .. ")")
            local contents = SC.Crucible.ReadBagItems(bag)
            local moved = 0
            for _, it in ipairs(contents) do
                local okM = pcall(Osi.ToInventory, it.uuid, characterGuid, 1, 1, 0)
                if not okM then okM = pcall(Osi.ToInventory, it.uuid, characterGuid, 1, 1) end
                if okM then moved = moved + 1 end
            end
            SC.Log("setup: moved out " .. tostring(moved) .. " items before replacing bag")
            pcall(Osi.RequestDelete, bag.uuid)
            char.bag = nil
            bag = nil
        end
    end

    -- 3) 真的没有行囊 -> 创建一次（绝不在已有行囊时新建）
    if not bag then
        local created = createBag(characterGuid, SC.BAG_TPL)
        if not created then
            SC.Log("setup: custom bag create failed -> vanilla fallback")
            created = createBag(characterGuid, SC.VANILLA_BAG_TPL)
        end
        if created then
            -- 只记录容器能力，不在同一帧删了重建（下一轮 setup 的 2.5 步会处理）
            SC.Log("setup: new bag " .. tostring(created)
                .. " isContainer=" .. tostring(SC.IsContainer(created)))
            char.bag = created
            bag = { uuid = created }
        end
    end

    if bag then
        char.bag = bag.uuid
        SC.Persist.MarkBag(characterGuid)
        SC.Log("setup: bag=" .. tostring(char.bag)
            .. " isContainer=" .. tostring(SC.IsContainer(char.bag))
            .. " items=" .. tostring(#SC.Crucible.ReadBagItems({ uuid = char.bag })))
    else
        SC.Log("setup: no bag")
    end
    SC.Log("setup: spellbook " .. tostring(SC.Safe(SC.Rewards.SpellBookDump, characterGuid)))

    -- sacrifice spell: AddSpell is idempotent, re-add to repair respec/lost spell
    local okSpell = pcall(Osi.AddSpell, characterGuid, SC.SKILL.SACRIFICE, 1, 1)
    SC.Log("setup: add sacrifice spell ok=" .. tostring(okSpell))

    if char.rewards then
        -- pending rewards restored from the save: make sure the skills exist
        for _, sk in ipairs(char.rewards.skills or {}) do
            pcall(Osi.AddSpell, characterGuid, sk, 1, 1)
        end
        SC.Log("setup: pending rewards kept skills="
            .. table.concat(char.rewards.skills or {}, ","))
    else
        -- no pending rewards: strip leftovers from older builds
        SC.Rewards.RemoveSkills(characterGuid, char.gen, "setup")
    end

    char.granted = true
    SC.State.Save(state)
    return bag ~= nil, false
end

function SC.Crucible.SetupAll(state)
    -- 多人（设计 §8）：每个玩家自己的角色（avatar）各一套；单机时只有 host 一个。
    -- avatar 枚举失败时回退 host，行为与旧版一致。
    local list = nil
    if SC.Multiplayer and SC.Multiplayer.Avatars then
        local okM, res = pcall(SC.Multiplayer.Avatars)
        if okM and type(res) == "table" then list = res end
    end
    if not list or #list == 0 then
        local host = SC.Host()
        if not host then
            SC.Log("setup: no host character yet")
            return false
        end
        list = { host }
    end
    local ok, anyLight = true, true
    for _, guid in ipairs(list) do
        local c = nil
        local okC, cc = pcall(SC.State.Char, state, guid)
        if okC then c = cc end
        if not (type(c) == "table" and c.granted == true) then
            local okOne, light = SC.Crucible.SetupChar(guid, state)
            ok = okOne and ok
            if not light then anyLight = false end
        end
    end
    -- 轻量确认时不做队友清扫（避免每次过图都对全队 RemoveSpell）
    if anyLight then return ok end
    -- 非 avatar 的队友（origin 同伴 / 雇佣兵）：只清理残留技能，不发行囊
    local isAvatar = {}
    for _, guid in ipairs(list) do isAvatar[guid] = true end
    for _, member in ipairs(SC.PartyMembers()) do
        if not isAvatar[member] then
            local c = state.chars and state.chars[member]
            if c and not c.rewards then
                SC.Rewards.RemoveSkills(member, c.gen, "setup-party")
            end
        end
    end
    return ok
end

-- ---------------------------------------------------------------------------
-- persuasion: 队伍最高「游说」面板总加值（设计 §3.1）
-- ---------------------------------------------------------------------------
local function persuadeBonus(guid)
    local ok, v = pcall(Osi.CalculatePassiveSkill, guid, "Persuasion")
    local n = ok and tonumber(v) or nil
    if not n then return 0 end
    return math.max(0, math.floor(n))
end

local function partyPersuasion()
    local best, who = 0, nil
    local members = SC.PartyMembers()
    for _, m in ipairs(members) do
        local b = persuadeBonus(m)
        if b > best then best, who = b, m end
    end
    return best, who, #members
end

-- ---------------------------------------------------------------------------
-- 熔炉献祭主流程
-- ---------------------------------------------------------------------------
local function isBusy(guid)
    local t = SC.Crucible.busy[guid]
    return t ~= nil
end

local function markBusy(guid)
    SC.Crucible.busy[guid] = true
    Ext.Timer.WaitFor(DRAW_COOLDOWN, function()
        SC.Crucible.busy[guid] = nil
    end)
end

local function rollDraws(tier, failChance, guid)
    local results, plan = {}, {}
    local failed = 0
    local saved = 0
    local chance = tonumber(failChance) or C.DRAW.FAIL_CHANCE
    local drawCount = C.DRAW.COUNT
    -- 转运护符（新编号 #20）：当天第一次大失败归零（每天一次，长休刷新）
    local talisReady = false
    if guid then
        local hasTalis = false
        local design = SC.DesignByIdx(20)
        local lv1 = design and design.levels and design.levels[1]
        if lv1 then
            local okP, v = pcall(Osi.HasPassive, guid, lv1.id)
            hasTalis = okP and tonumber(v) == 1
        end
        talisReady = hasTalis and not SC.Persist.TalismanUsed(guid)
    end
    for _ = 1, drawCount do
        local isFail = math.random() < chance
        local negated = false
        if isFail and talisReady then
            SC.Persist.SetTalismanUsed(guid, true)
            talisReady = false
            saved = saved + 1
            isFail = false
            negated = true
        end
        local prefix = negated and "talis+" or ""
        if isFail then
            failed = failed + 1
            results[#results + 1] = "fail"
        else
            local cat = SC.CategoryRoll(tier)
            if cat == "temp" then
                results[#results + 1] = "temp"
                plan["liquid"] = true
            elseif cat == "permanent" then
                local pt = SC.PermTierRoll()
                results[#results + 1] = prefix .. "permanent_" .. pt
                plan["permanent_" .. pt] = true
            else
                results[#results + 1] = prefix .. cat
                plan[cat] = true
            end
        end
    end
    local skills = {}
    for kind in pairs(plan) do
        local sk = SC.KIND_SKILL[kind]
        if sk then skills[#skills + 1] = sk end
    end
    local ORDER = {
        SCR_Spell_RwMaterial = 1,
        SCR_Spell_RwConsumable = 2,
        SCR_Spell_RwLiquid = 3,
        SCR_Spell_RwGold = 4,
        SCR_Spell_RwPurple = 5,
        SCR_Spell_RwBlue = 6,
    }
    table.sort(skills, function(a, b)
        return (ORDER[a] or 99) < (ORDER[b] or 99)
    end)
    if saved > 0 then
        SC.Log("talisman: negated 1 failure (no debuff applied, grudge untouched)")
    end
    return results, skills, failed
end

-- 角色显示名（Hunter.lua 同款三段回退，最后回退「未知」）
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

function SC.Crucible.OnSacrifice(characterGuid)
    characterGuid = SC.NormCharId(characterGuid)
    if not characterGuid then return end
    if isBusy(characterGuid) then
        SC.Log("sacrifice ignored: cooldown")
        return
    end
    markBusy(characterGuid)

    local state = SC.State.Load()
    local char = SC.State.Char(state, characterGuid)
    if not char then return end

    if char.used >= SC.UsesPerRest() then
        SC.Log("sacrifice rejected: no uses left (" .. tostring(char.used) .. ")")
        SC.Alert(characterGuid, SC.Loca.notif_limit)
        SC.SaveLog()
        return
    end

    local okC, inCombat = pcall(Osi.IsInCombat, characterGuid)
    if okC and tonumber(inCombat) == 1 then
        SC.Log("sacrifice rejected: in combat")
        SC.Alert(characterGuid, SC.Loca.notif_combat)
        SC.SaveLog()
        return
    end

    local bag = SC.Crucible.FindBag(characterGuid, char.bag)
    if not bag then
        SC.Log("sacrifice: bag missing -> running setup")
        SC.Crucible.SetupChar(characterGuid, state)
        bag = SC.Crucible.FindBag(characterGuid, char.bag)
    end
    if not bag then
        SC.Log("sacrifice rejected: no bag")
        pcall(Osi.OpenMessageBox, characterGuid, "熔炉行囊丢失。")
        SC.SaveLog()
        return
    end
    char.bag = bag.uuid

    local items = SC.Crucible.ReadBagItems(bag)
    local totalCount = 0
    for _, it in ipairs(items) do
        -- 金币整堆按 1 件计；其它物品按堆叠数量计
        local gold, raw = SC.IsGoldStack(it.uuid, it.handle)
        if gold then
            -- 整堆金币只占 1 件（价值仍按面值全额计入）
            totalCount = totalCount + 1
            SC.Log("gold stack counted as 1: " .. tostring(raw))
            it.gold = true
        else
            totalCount = totalCount + SC.StackAmount(it.uuid)
        end
    end
    if #items > 0 then totalCount = math.max(totalCount, 1) end
    SC.Log("bag stacks=" .. tostring(#items) .. " items=" .. tostring(totalCount))

    -- 单次投入上限（设计 §2 / §9）
    if totalCount > C.DRAW.ITEM_LIMIT then
        SC.Log("sacrifice rejected: over limit " .. tostring(totalCount))
        pcall(Osi.OpenMessageBox, characterGuid,
            "行囊内物品总件数超过单次上限 " .. tostring(C.DRAW.ITEM_LIMIT)
            .. "。（本次 " .. tostring(totalCount) .. " 件）")
        SC.SaveLog()
        return
    end

    -- 任务/剧情物品整次拒绝（Unique/已装备无法放进容器，靠引擎保证）
    -- 我们自己的 6 个模板本身带 StoryItem（橙框标记），必须白名单，否则原液回炉会被拒。
    local STORY_WHITELIST = {
        ["5c100001-0000-4000-8000-000000000001"] = true, -- 熔炉行囊
        ["5c100002-0000-4000-8000-000000000002"] = true, -- 熔炉原液
        ["5c100003-0000-4000-8000-000000000003"] = true, -- 灵液（金）
        ["5c100004-0000-4000-8000-000000000004"] = true, -- 灵液（紫）
        ["5c100005-0000-4000-8000-000000000005"] = true, -- 灵液（蓝）
        ["5c100006-0000-4000-8000-000000000006"] = true, -- #17 献祭容器
    }
    for _, it in ipairs(items) do
        local tpl = SC.TplOf(it.uuid)
        if not (tpl and STORY_WHITELIST[tpl]) then
            -- Osi.IsStoryItem 原版用法是 2 参（item, 0/1）；1 参签名不存在，故 2 参优先、失败再退回 1 参。
            local okS, isStory = pcall(Osi.IsStoryItem, it.uuid, 1)
            if not okS then okS, isStory = pcall(Osi.IsStoryItem, it.uuid) end
            if okS and tonumber(isStory) == 1 then
                SC.Log("sacrifice rejected: story item " .. tostring(it.handle or it.uuid))
                pcall(Osi.OpenMessageBox, characterGuid, "行囊里存在任务/剧情物品。")
                SC.SaveLog()
                return
            end
        end
    end

    -- 原液回炉：行囊内仅 1 瓶原液（设计 §3.8）
    local recycle = false
    local essenceCount = 0
    for _, it in ipairs(items) do
        if SC.Crucible.IsEssenceItem(it) then essenceCount = essenceCount + 1 end
    end
    if essenceCount > 0 then
        if #items == 1 and essenceCount == 1 then
            recycle = true
        else
            SC.Log("sacrifice rejected: essence mixed with other items")
            pcall(Osi.OpenMessageBox, characterGuid, "原液只能单独回炉。")
            SC.SaveLog()
            return
        end
    end

    -- 估值（设计 §3.1：官方 GoldValues 离线表 × 堆叠数）
    local totalBase = 0
    if recycle then
        totalBase = C.ITEM.ESSENCE_PRICE   -- 3000，下面按 2400 封顶
        SC.Log("recycle essence by 2400")
    else
        for _, it in ipairs(items) do
            local v, d = SC.ItemBaseValue(it.uuid)
            v = math.floor(v)
            it.value = v
            totalBase = totalBase + v
            SC.Log(string.format("item tpl=%s stack=%s value=%d src=%s unit=%s runtime=%s",
                tostring(d.tpl), tostring(d.amount), v, tostring(d.src),
                tostring(d.unit), tostring(d.runtime)))
        end
    end

    local p, pWho, pCount = partyPersuasion()
    local A
    if recycle then
        A = C.A.CAP
    else
        A = math.floor(totalBase * C.A.RATE * (1 + C.A.PERSUASION * p))
        A = math.max(0, math.min(A, C.A.CAP))
    end
    local B = math.ceil(A / C.A.DIV)
    B = math.min(B, 800)
    local tier = SC.TierFor(B)
    SC.Log(string.format("convert A=%d B=%d tier=%d base=%d persuade=%d(from %s of %d) recycle=%s items=%d",
        A, B, tier, totalBase, p, tostring(pWho), pCount, tostring(recycle), #items))

    -- 消耗行囊内容（容器本身保留）
    local deleted = 0
    for _, it in ipairs(items) do
        if pcall(Osi.RequestDelete, it.uuid) then deleted = deleted + 1 end
    end
    SC.Log("consumed items=" .. tostring(deleted))

    -- 计次 + 新一代转换；旧的奖励技能作废
    SC.State.SetUsed(state, characterGuid, (tonumber(char.used) or 0) + 1)
    local gen = (tonumber(char.gen) or 0) + 1
    char.gen = gen
    char.rewards = nil
    SC.Persist.SetTier(characterGuid, nil)
    SC.Rewards.RemoveSkills(characterGuid, gen, "convert-start")
    SC.State.Save(state)

    local chance, grudge = SC.Debuffs.FailChance(state, characterGuid)
    local results, skills, failed = rollDraws(tier, chance, characterGuid)
    SC.Log(string.format("draws=%s skills=%s failed=%d failChance=%.2f grudge=%d",
        table.concat(results, ","), table.concat(skills, ","), failed, chance, grudge))

    local failText = {}
    local applied = {}
    if failed > 0 then
        -- 每次大失败给随机一名可承载队员挂 1 条 debuff（设计 §6.2）
        for _ = 1, failed do
            local okD, member, id = pcall(SC.Debuffs.ApplyOne, state, characterGuid)
            if not okD then
                SC.Log("debuff error: " .. tostring(member))
            elseif member then
                SC.Log("debuff applied " .. tostring(id) .. " -> " .. tostring(member))
                applied[#applied + 1] = { member = member, id = id }
                failText[#failText + 1] = charName(member) .. " 获得「"
                    .. SC.Debuffs.NameOf(id) .. "」"
            else
                SC.Log("debuff: no carrier this draw")
            end
        end
    end
    local fatalText, fatalName = nil, nil
    if failed >= C.DRAW.COUNT then
        -- 3 抽全大失败 → 致命升级（设计 §6.5）；Resolve 现在还会回传被升级的 debuff id
        local okF, text, _who, fid = pcall(SC.Fatal.Resolve, state, applied, characterGuid)
        if okF then
            fatalText = text
            if fid then fatalName = SC.Debuffs.NameOf(fid) end
        else
            SC.Log("fatal error: " .. tostring(text))
        end
    end
    local parts = { "档位 " .. tostring(tier) .. "，奖励技能 " .. tostring(#skills) .. " 个" }
    local chanceNow = nil
    local grudgeNow = nil
    if failed > 0 then
        chanceNow, grudgeNow = SC.Debuffs.FailChance(state, characterGuid)
        local line = "大失败 " .. tostring(failed) .. " 次"
        if #failText > 0 then line = line .. "：" .. table.concat(failText, "、") end
        line = line .. string.format("（下次大失败率 %d%%）",
            math.floor((chanceNow or 0) * 100 + 0.5))
        parts[#parts + 1] = line
    end
    if fatalText then parts[#parts + 1] = fatalText end
    if recycle then parts[#parts + 1] = "原液回炉按 2400 计" end
    SC.Log("sacrifice done: " .. table.concat(parts, "；"))

    -- 玩家提示：大失败汇总（一次操作只弹一个框；failed == 0 不弹）
    -- 经验教训：文本过长（前几版 ~200 字）会让客户端在关框时崩（0xC0000005）；这里固定成
    -- 短行多行格式。行结构：大失败 N 次 / 角色：debuff / 致命升级：debuff / 失败率：X％
    if failed > 0 then
        local lines = { "大失败 " .. tostring(failed) .. " 次：" }
        for _, a in ipairs(applied) do
            lines[#lines + 1] = charName(a.member) .. "：" .. SC.Debuffs.NameOf(a.id)
        end
        if fatalText then
            -- 只写 debuff 名，不写效果
            lines[#lines + 1] = "致命升级：" .. (fatalName or fatalText)
        end
        lines[#lines + 1] = string.format("失败率：%d％",
            math.floor((chanceNow or 0) * 100 + 0.5))
        local send = table.concat(lines, "\n")
        SC.Log("box: " .. send:gsub("\n", " | "))
        Ext.Timer.WaitFor(600, function()
            local okB, errB = pcall(Osi.OpenMessageBox, characterGuid, send)
            SC.Log("box open ok=" .. tostring(okB)
                .. (okB and "" or (" err=" .. tostring(errB))))
            SC.SaveLog()
        end)
    end

    -- 两段式：先让 RemoveSpell 在帧末落地，再发新技能
    Ext.Timer.WaitFor(400, function()
        local st = SC.State.Load()
        if type(st) ~= "table" then return end
        local c = st.chars and st.chars[characterGuid]
        if not c then return end
        if (tonumber(c.gen) or 0) ~= gen then
            SC.Log("grant skipped: generation changed")
            return
        end
        SC.Rewards.GrantSkills(st, characterGuid, gen, tier, results, skills)
    end)

    SC.SaveLog()
end

-- ---------------------------------------------------------------------------
-- 灵液使用（P2 主实装；P1b 只记录）
-- ---------------------------------------------------------------------------
-- 原液使用：永久 buff 一律走 **被动/特性**（PassiveData + Osi.AddPassive），
-- 不能用状态（状态会被长休清掉，而且会在头像旁多一个图标）。
-- 抽取逻辑在 Server/PermDraw.lua（数据驱动，按 kind 分派；2026-11-30 重写）。
-- 档位池见 Shared/Data/Perms.lua。
local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function addPassive(guid, id)
    if not id or hasPassive(guid, id) then return false end
    local ok = pcall(Osi.AddPassive, guid, id)
    return ok
end

local function removePassive(guid, id)
    if id then pcall(Osi.RemovePassive, guid, id) end
end


-- 元素亲和（#8，设计 §5.4）：攻击命中额外 1d6 随机元素；每长休刷新元素。
-- 10 条**可见**被动，名称都是「元素亲和」，描述各写自己的元素；任意时刻只挂 1 条，
-- 所以角色面板只显示一个名字、描述随当日元素变化。也不需要额外存档位。
SC.Crucible.affinityBusy = SC.Crucible.affinityBusy or {}

local function affinityDesign()
    return SC.DesignByIdx(8)
end

-- 身上当前的元素条目（没有则 nil）
function SC.Crucible.CurrentAffinity(guid)
    guid = SC.NormCharId(guid)
    local design = affinityDesign()
    if not guid or not design then return nil end
    for _, e in ipairs(design.elements or {}) do
        if hasPassive(guid, e.id) then return e end
    end
    return nil
end

function SC.Crucible.RefreshAffinity(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local design = affinityDesign()
    if not design then return end
    if SC.PermDraw.OwnedLevel(guid, design) <= 0 then return end
    -- UserCharacterLongRested 每个休息的队员各触发一次，短时间去重
    if SC.Crucible.affinityBusy[guid] then
        SC.Log("affinity: refresh skipped (recent)")
        return
    end
    SC.Crucible.affinityBusy[guid] = true
    Ext.Timer.WaitFor(3000, function() SC.Crucible.affinityBusy[guid] = nil end)

    local worn = SC.Crucible.CurrentAffinity(guid)
    -- 每长休在 10 种元素里随机刷新（允许与上次相同，设计原意）
    local pool = {}
    for _, e in ipairs(design.elements or {}) do pool[#pool + 1] = e end
    if #pool == 0 then
        SC.Log("affinity: no element to refresh to")
        return
    end
    local pick = pool[math.random(#pool)]
    if worn then removePassive(guid, worn.id) end
    -- RemovePassive 同帧可能还没落地，等一帧再加
    Ext.Timer.WaitFor(80, function()
        addPassive(guid, pick.id)
        pcall(SC.Aura.Invalidate, guid)
        SC.Log("affinity: refresh " .. tostring(worn and worn.element or "none")
            .. " -> " .. tostring(pick.element) .. " (" .. tostring(pick.cn) .. ")"
            .. " addPassive=" .. tostring(hasPassive(guid, pick.id))
            .. " oldStill=" .. tostring(worn ~= nil and hasPassive(guid, worn.id)))
        SC.SaveLog()
        -- 不弹消息框（用户 2026-11-29 决定）：只看角色面板描述与实际伤害类型
    end)
end

local function rollRing()
    local total = 0
    for _, w in ipairs(C.RING_P) do total = total + w end
    local r = math.random(total)
    local acc = 0
    for i, w in ipairs(C.RING_P) do
        acc = acc + w
        if r <= acc then return i - 1 end
    end
    return 0
end

function SC.Crucible.OnLiquidUsed(characterGuid)
    characterGuid = SC.NormCharId(characterGuid)
    if not characterGuid then return end
    local ring = rollRing()
    local pool = SC.TempBuffs[ring]
    if (not pool) or #pool == 0 then
        ring = 0
        pool = SC.TempBuffs[0]
    end
    if (not pool) or #pool == 0 then
        SC.Log("liquid: no temp buff pool")
        return
    end
    local entry = pool[math.random(#pool)]
    local turns = tonumber(entry.turns) or 10
    local applied = {}
    for _, st in ipairs(entry.statuses or { entry.status }) do
        if st ~= "SELF" then
            local ok = pcall(Osi.ApplyStatus, characterGuid, st, turns)
            SC.Log("liquid: apply " .. tostring(st) .. " ok=" .. tostring(ok)
                .. " turns=" .. tostring(turns))
            if ok then applied[#applied + 1] = st end
        end
    end
    SC.Log("liquid: ring=" .. tostring(ring) .. " buff=" .. tostring(entry.name)
        .. " effect=" .. tostring(entry.effect)
        .. " status=" .. table.concat(applied, ","))
    SC.Alert(characterGuid, SC.Loca.notif_liquid,
        tostring(entry.name) .. "（" .. tostring(entry.effect) .. "）")
    SC.SaveLog()
end

return SC.Crucible
