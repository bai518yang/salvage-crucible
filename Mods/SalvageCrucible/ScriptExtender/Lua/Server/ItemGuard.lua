-- 物品保护（设计 §4 / §9）
--
-- 覆盖对象（只认这 5 个 RootTemplate，其它物品一律不管）：
--   5c100001 熔炉行囊      bag      不可卖(StoryItem) / 不可偷 / 不可投 / 不可丢 / 不可存营地箱 / 绑定
--   5c100002 熔炉原液      liquid   不可卖 / 不可偷 / 不可投 / 丢弃即销毁
--   5c100003/4/5 熔炉灵液  conc     不可卖 / 不可偷 /（可投，不管）
--   （5c100006 是 #17 的献祭容器，不在本模块范围）
--
-- 模板侧已在 t294_item_protection.py 里写死：StoryItem=true、CanBePickpocketed=false、
-- CanBeImprovisedWeapon=false（行囊+原液）；stats 侧 SC_Main.txt 加了 Flags
-- "ThrownImmunity"（行囊再加 Unstorable）。本模块只补模板/字段管不到的部分：
--   1) DroppedBy：原液/灵液被丢 → RequestDelete；行囊被丢 → 移回主人背包
--   2) UserCampChestChanged：行囊被送进营地箱 → 挪回主人
--   3) 读档/进图 +8s：行囊不在主人背包 → 先从营地箱找回，仍没有就补发一个
-- 不轮询；每次事件只在真的碰到我们物品时打日志。
SC = SC or {}
SC.ItemGuard = SC.ItemGuard or {}

local BAG_TPL = "5c100001-0000-4000-8000-000000000001"
local LIQUID_TPL = "5c100002-0000-4000-8000-000000000002"
local CONC_TPLS = {
    ["5c100003-0000-4000-8000-000000000003"] = true,
    ["5c100004-0000-4000-8000-000000000004"] = true,
    ["5c100005-0000-4000-8000-000000000005"] = true,
}

local KINDS = {
    [BAG_TPL] = "bag",
    [LIQUID_TPL] = "liquid",
}
for tpl in pairs(CONC_TPLS) do KINDS[tpl] = "conc" end

SC.ItemGuard.BAG_TPL = BAG_TPL

local recent = {}      -- 去重（同一物品 800ms 内只处理一次）
local arityLogged = {} -- 每种事件只打一次实际 arity

-- ---------------------------------------------------------------------------
-- 基础设施
-- ---------------------------------------------------------------------------
local function log(msg)
    SC.Log("itemguard: " .. tostring(msg))
end

local function save()
    pcall(SC.SaveLog)
end

local function short(guid)
    local u = SC.NormCharId(guid)
    if u then return string.sub(u, 1, 8) end
    return tostring(guid)
end

local function callT(fn)
    local ok, res = pcall(fn)
    if ok then return true, res end
    return false, tostring(res)
end

local function dedupe(key, ms)
    if recent[key] then return false end
    recent[key] = true
    Ext.Timer.WaitForRealtime(ms or 800, function() recent[key] = nil end)
    return true
end

-- 物品 -> (kind, 模板 uuid)；不是我们 5 个模板就 nil
local function kindOf(v)
    if type(v) ~= "string" or v == "" then return nil, nil end
    local ok, tpl = pcall(SC.TplOf, v)
    if not ok or type(tpl) ~= "string" then return nil, nil end
    tpl = string.lower(tpl)
    return KINDS[tpl], tpl
end

-- 事件参数里挑出「我们的物品」和「另一个角色 uuid」
local function splitArgs(...)
    local item, kind, itemTpl, who
    local n = select("#", ...)
    for i = 1, n do
        local v = select(i, ...)
        local k, tpl = kindOf(v)
        if k and not item then
            item, kind, itemTpl = v, k, tpl
        elseif not who then
            local u = SC.NormCharId(v)
            if u then who = u end
        end
    end
    return item, kind, itemTpl, who
end

local function noteArity(name, n)
    if arityLogged[name] then return end
    arityLogged[name] = true
    log("event " .. tostring(name) .. " arity=" .. tostring(n) .. " (首个命中)")
end

-- 角色背包里是否有某个模板（不上容器，只看直属 inventory）
local function hasTpl(charGuid, tpl)
    if not charGuid or not tpl then return false end
    local ok, items = pcall(function() return SC.Crucible and SC.Crucible.ScanItems(charGuid) end)
    if not ok or type(items) ~= "table" then return false end
    local want = string.lower(tpl)
    for _, it in ipairs(items) do
        if type(it.tpl) == "string" and string.lower(it.tpl) == want then return true end
    end
    return false
end

-- 容器或角色背包里的物品 uuid 列表（直属 inventory）
local function ownerItems(ownerGuid)
    local out = {}
    if not ownerGuid then return out end
    local ok, ent = pcall(Ext.Entity.Get, ownerGuid)
    if not ok or not ent then return out end
    local okIO, invOwner = pcall(function() return ent.InventoryOwner end)
    if not okIO or not invOwner then return out end
    local okL, list = pcall(function() return invOwner.Inventories end)
    if not okL or not list then return out end
    local okN, n = pcall(function() return #list end)
    if not okN or not n then return out end
    for i = 1, n do
        local okC, cont = pcall(function() return list[i].InventoryContainer end)
        if okC and cont then
            local okT, tabs = pcall(function() return cont.Items end)
            if okT and tabs then
                for _, slot in pairs(tabs) do
                    local okI, item = pcall(function() return slot.Item end)
                    if okI and item then
                        local okU, uuid = pcall(function() return item.Uuid.EntityUuid end)
                        if okU and uuid then out[#out + 1] = tostring(uuid) end
                    end
                end
            end
        end
    end
    return out
end

-- 任务物品标记（橙框）：StoryItem 是「实例」标志（eoc::item_template::IsStoryItem 组件
-- 在实例化时从模板复制），所以模板改了之后，存档里的旧实例必须运行时补标。
-- 原版签名依据：IsStoryItem(item, 0/1) 是 2 参条件（Shared.pak story 有 4 处用法），
-- SetStoryItem 同族 → SetStoryItem(item, 1)。幂等：已经是 story 就直接返回。
function SC.ItemGuard.MarkStory(item)
    if type(item) ~= "string" or item == "" then return false end
    local okQ, v = pcall(Osi.IsStoryItem, item, 1)
    if okQ and tonumber(v) == 1 then return false end
    local ok, err = callT(function() return Osi.SetStoryItem(item, 1) end)
    log("mark story item=" .. short(item) .. " ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    return ok
end

-- 把某个角色身上我们 5 个模板的旧实例全部补标（幂等；只统计真正补上的）
local function markOwnedItems(charGuid, why)
    local marked = 0
    for _, uuid in ipairs(ownerItems(charGuid)) do
        local kind = kindOf(uuid)
        if kind and SC.ItemGuard.MarkStory(uuid) then marked = marked + 1 end
    end
    if marked > 0 then
        log(string.format("marked story items=%d owner=%s why=%s", marked, short(charGuid), tostring(why)))
    end
end

-- 把物品挪进角色背包：MoveItemTo 优先，其次 ToInventory 三种签名
local function moveToChar(item, char)
    local ok = callT(function() return Osi.MoveItemTo(item, char) end)
    if not ok then ok = callT(function() return Osi.ToInventory(item, char, 1, 1, 0) end) end
    if not ok then ok = callT(function() return Osi.ToInventory(item, char, 1, 1) end) end
    if not ok then ok = callT(function() return Osi.ToInventory(item, char) end) end
    return ok
end

-- 补发一个（用项目现成的 CreateAt+ToInventory 助手；会丢容器内容，只在最后兜底用）
local function grantItem(char, tpl)
    if not (char and tpl and SC.CreateItemAtInventory) then return nil end
    local ok, item = pcall(SC.CreateItemAtInventory, tpl, char)
    if ok and item then
        -- 多人：补发后同步 state 里的 bag uuid，BagOwner() 才不会指旧袋子
        if SC.Multiplayer and SC.Multiplayer.SetBag then
            pcall(SC.Multiplayer.SetBag, char, item)
        end
        return item
    end
    return nil
end

-- 行囊 uuid → 主人（多人：按发放记录；取不到返回 nil，调用方再走旧兜底）
local function recordedBagOwner(item)
    if not (SC.Multiplayer and SC.Multiplayer.BagOwner) then return nil end
    local ok, o = pcall(SC.Multiplayer.BagOwner, item)
    if ok then return o end
    return nil
end

-- 当前等级里的营地旅行箱（模板名含 campchest；找不到返回 nil）
local function findCampChest()
    local ok, ents = pcall(function() return Ext.Entity.GetAllEntitiesWithComponent("InventoryOwner") end)
    if not ok or type(ents) ~= "table" then return nil end
    local seen = 0
    for _, e in pairs(ents) do
        seen = seen + 1
        if seen > 2000 then break end
        local okC, sc = pcall(function() return e.ServerCharacter end)
        if not okC or sc == nil then
            local okU, uuid = pcall(function() return e.Uuid.EntityUuid end)
            if okU and uuid then
                uuid = tostring(uuid)
                local okT, tpl = pcall(SC.TplOf, uuid)
                if okT and type(tpl) == "string"
                    and string.find(string.lower(tpl), "campchest", 1, true) then
                    return uuid
                end
            end
        end
    end
    return nil
end

-- 行囊的主人：取第一个「被标记发过行囊」的队员
local function bagOwner()
    local ok, members = pcall(SC.PartyMembers)
    if not ok or type(members) ~= "table" then return nil end
    for _, guid in ipairs(members) do
        local marked = false
        local okP, v = pcall(SC.Persist.BagMarked, guid)
        if okP then marked = v end
        if marked then return guid end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- 核心处理
-- ---------------------------------------------------------------------------
-- 把行囊放回主人；move 失败则删了补发（会丢袋内物品，日志会写明）
local function restoreBag(item, owner)
    -- 多人：行囊归位优先按“发给了谁”的记录（多袋时不能取第一个被标记的队员）
    owner = recordedBagOwner(item) or owner or bagOwner() or SC.Host()
    if not owner then
        log("restoreBag: no owner for bag " .. short(item))
        return false
    end
    local moved = moveToChar(item, owner)
    log(string.format("restore bag=%s owner=%s move=%s", short(item), short(owner), tostring(moved)))
    if moved then
        pcall(SC.ItemGuard.MarkStory, item)
        Ext.Timer.WaitForRealtime(500, function()
            pcall(SC.ItemGuard.MarkStory, item)   -- 落位后幂等补一次
            if hasTpl(owner, BAG_TPL) then return end
            log("restore verify failed -> regrant bag (contents lost)")
            pcall(Osi.RequestDelete, item)
            local newItem = grantItem(owner, BAG_TPL)
            if newItem then pcall(SC.ItemGuard.MarkStory, newItem) end
            log("regrant bag=" .. tostring(newItem) .. " owner=" .. short(owner))
            save()
        end)
        save()
        return true
    end
    pcall(Osi.RequestDelete, item)
    local newItem = grantItem(owner, BAG_TPL)
    if newItem then pcall(SC.ItemGuard.MarkStory, newItem) end
    log("regrant bag(after move fail)=" .. tostring(newItem) .. " owner=" .. short(owner))
    save()
    return newItem ~= nil
end

local function dropHandler(name, ...)
    local item, kind, itemTpl, who = splitArgs(...)
    if not item then return end
    if not dedupe(item, 800) then return end
    noteArity(name, select("#", ...))
    log(string.format("drop kind=%s tpl=%s item=%s by=%s", tostring(kind), tostring(itemTpl),
        short(item), tostring(who and short(who) or "?")))
    if kind == "bag" then
        restoreBag(item, who)
    else
        local ok, err = callT(function() return Osi.RequestDelete(item) end)
        log(string.format("drop destroy kind=%s ok=%s%s", tostring(kind), tostring(ok),
            ok and "" or (" err=" .. tostring(err))))
        save()
    end
end

-- 行囊进营地箱 → 挪回主人
-- 原版签名（Shared.pak / GLO_Camp.txt:4090）：UserCampChestChanged(_UserId, _Chest)
-- 第 2 参就是箱子实体，第 1 参是 user id（不是角色 uuid），不用它。
local function campChestHandler(chest)
    if type(chest) ~= "string" then chest = nil end
    if not chest then chest = findCampChest() end
    if not chest then return end
    for _, uuid in ipairs(ownerItems(chest)) do
        local kind, itemTpl = kindOf(uuid)
        if kind == "bag" and dedupe(uuid, 2000) then
            log("campchest bag found uuid=" .. short(uuid) .. " chest=" .. short(chest) .. " -> pull back")
            restoreBag(uuid, nil)
        end
    end
end

-- 在其它队员背包里找行囊（读档/换人后可能跑到别人身上）
local function findBagOnOthers(selfGuid)
    local ok, members = pcall(SC.PartyMembers)
    if not ok or type(members) ~= "table" then return nil end
    for _, g in ipairs(members) do
        if g ~= selfGuid then
            for _, uuid in ipairs(ownerItems(g)) do
                local kind = kindOf(uuid)
                if kind == "bag" then
                    local o = recordedBagOwner(uuid)
                    -- 有明确主人且不是自己 → 不是“跑错位置”的袋子，别动
                    if (not o) or o == selfGuid then return uuid, g end
                end
            end
        end
    end
    return nil
end

-- 读档/进图自检（+8s，等 Crucible 自己的 setup 先跑完，避免双发）
local function checkOwnerBags(reason)
    local ok, members = pcall(SC.PartyMembers)
    if not ok or type(members) ~= "table" then return end
    for _, guid in ipairs(members) do
        local marked = false
        local okP, v = pcall(SC.Persist.BagMarked, guid)
        if okP then marked = v end
        if marked and not hasTpl(guid, BAG_TPL) then
            -- 1) 在别人背包里 → 挪回来
            local onOther, otherGuid = findBagOnOthers(guid)
            if onOther then
                log("check[" .. tostring(reason) .. "]: bag on " .. short(otherGuid) .. " -> move back")
                restoreBag(onOther, guid)
            else
                -- 2) 在营地箱 → 挪回来
                local chest = findCampChest()
                local found = nil
                if chest then
                    for _, uuid in ipairs(ownerItems(chest)) do
                        local kind = kindOf(uuid)
                        if kind == "bag" then
                            local o = recordedBagOwner(uuid)
                            if (not o) or o == guid then found = uuid break end
                        end
                    end
                end
                if found then
                    log("check[" .. tostring(reason) .. "]: bag in camp chest -> pull back")
                    restoreBag(found, guid)
                else
                    -- 3) 真的没了 → 补发
                    log("check[" .. tostring(reason) .. "]: bag missing -> regrant owner=" .. short(guid))
                    local newItem = grantItem(guid, BAG_TPL)
                    if newItem then pcall(SC.ItemGuard.MarkStory, newItem) end
                    log("regrant bag=" .. tostring(newItem) .. " owner=" .. short(guid))
                end
            end
        end
        -- 旧实例补橙框（模板改之前发出去的 行囊/原液/灵液 都在这里补；幂等）
        markOwnedItems(guid, reason)
    end
    save()
end

-- ---------------------------------------------------------------------------
-- 安装
-- ---------------------------------------------------------------------------
local function register(name, arities, fn)
    local parts = {}
    for _, a in ipairs(arities) do
        local ok, err = pcall(function()
            Ext.Osiris.RegisterListener(name, a, "after", function(...)
                local ok2, err2 = pcall(fn, name, ...)
                if not ok2 then log("handler error " .. name .. ": " .. tostring(err2)) end
            end)
        end)
        parts[#parts + 1] = tostring(a) .. "=" .. tostring(ok)
        if not ok and err then parts[#parts] = parts[#parts] .. "(" .. tostring(err) .. ")" end
    end
    log("listener " .. name .. " " .. table.concat(parts, ","))
end

function SC.ItemGuard.Install()
    if SC.ItemGuard.installed then
        log("install skipped (already installed)")
        return
    end
    SC.ItemGuard.installed = true

    -- 原版签名（Shared.pak，可直接引用）：
    --   DroppedBy((ITEM)_Item, _Mover)            → arity 2，见 _Disturbance_PickupWeapon.txt:77
    --   UserCampChestChanged(_UserId, _NewChest)  → arity 2，见 GLO_Camp.txt:4090
    register("DroppedBy", { 2 }, dropHandler)
    register("UserCampChestChanged", { 2 }, function(_, _, chest)
        local ok, err = pcall(campChestHandler, chest)
        if not ok then log("campchest handler error " .. tostring(err)) end
    end)

    local okH = pcall(function()
        Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function(level)
            Ext.Timer.WaitForRealtime(8000, function()
                local ok2, err = pcall(checkOwnerBags, "level+8s")
                if not ok2 then log("check error " .. tostring(err)) end
            end)
        end)
    end)
    log("install LevelGameplayStarted hook=" .. tostring(okH))
    Ext.Timer.WaitForRealtime(10000, function()
        local ok2, err = pcall(checkOwnerBags, "install+10s")
        if not ok2 then log("check error " .. tostring(err)) end
    end)
    save()
end

return SC.ItemGuard
