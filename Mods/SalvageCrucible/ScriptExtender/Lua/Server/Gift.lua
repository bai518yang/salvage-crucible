-- 熔炉馈赠（设计 §5.4 #17）：每叠每长休多 1 件「精良（绿色）及以上」消耗品。
-- 长休时结算：对每个带该 buff 的队伍成员，按其层数发放对应数量的消耗品。

SC.Gift = SC.Gift or {}

local RARITY_OK = { Uncommon = true, Rare = true, VeryRare = true }

local function giftLevel(guid)
    for _, design in ipairs((SC.Perms or {}).blue or {}) do
        if design.idx == 15 then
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

-- GUID 归一化：DB_PartyMembers 里同一个角色可能同时以
--   "Elves_Female_High_Player_<guid>" 和 "<guid>" 两种形式出现，
-- 所以只取末尾那串标准 GUID 做去重键。
local GUID_PATTERN = "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x"
local function normGuid(v)
    if type(v) ~= "string" then return nil end
    local g = v:match("(" .. GUID_PATTERN .. ")")
    if g then return g:lower() end
    local s = v:gsub("%s+", ""):lower()
    if s == "" then return nil end
    return s
end

-- 枚举队伍成员：DB_PartyMembers（当前出战队伍）+ 主角，按归一化 GUID 去重
local function partyMembers()
    local out, seen = {}, {}
    local ok, rows = pcall(function() return Osi.DB_PartyMembers:Get(nil) end)
    if ok and type(rows) == "table" then
        for _, row in ipairs(rows) do
            local gu = row[1] or row
            local key = normGuid(gu)
            if key and not seen[key] then
                seen[key] = true
                out[#out + 1] = gu
            end
        end
    end
    local host = Osi.GetHostCharacter()
    local hkey = normGuid(host)
    if hkey and not seen[hkey] then
        seen[hkey] = true
        out[#out + 1] = host
    end
    return out
end

local function goodPool()
    local pool = {}
    for _, e in ipairs((SC.Pools and SC.Pools.consumables) or {}) do
        local r = e.rarity
        if r ~= nil and RARITY_OK[r] then
            pool[#pool + 1] = e
        end
    end
    for _, e in ipairs((SC.ModConsumables and SC.ModConsumables.List()) or {}) do
        local r = e.rarity
        if r ~= nil and RARITY_OK[r] then
            pool[#pool + 1] = e
        end
    end
    return pool
end

-- 发一件，失败就换一个候选（模板来自未启用的 mod 时会失败）
local function grantOne(pool, guid)
    if #pool == 0 then return nil end
    for _ = 1, math.min(6, #pool) do
        local e = pool[math.random(#pool)]
        local item = SC.CreateItemAtInventory(e.tpl, guid)
        if item then return e end
    end
    return nil
end

function SC.Gift.OnLongRest(restedGuid)
    -- 同一次长休只结算一次：UserCharacterLongRested 会对每个队员各触发一次。
    -- 用 Ext.Timer.WaitFor 复位标记（不要用时间戳比较：GameTime 不可用时 os.time 是秒，会永久跳过）。
    if SC.Gift.busy then
        SC.Log("gift: skipped duplicate long-rest event")
        SC.SaveLog()
        return
    end
    SC.Gift.busy = true
    Ext.Timer.WaitFor(3000, function() SC.Gift.busy = false end)

    local pool = goodPool()
    if #pool == 0 then
        SC.Log("gift: no consumable pool")
        SC.SaveLog()
        return
    end
    local total = 0
    local members = partyMembers()
    SC.Log("gift: party members=" .. tostring(#members))
    for _, member in ipairs(members) do
        local lv = giftLevel(member)
        SC.Log("gift: member " .. tostring(member) .. " lv=" .. tostring(lv))
        if lv > 0 then
            local per = (SC.Consts and SC.Consts.GIFT and SC.Consts.GIFT.PER_STACK) or 3
            local count = per * lv
            local gave = 0
            for _ = 1, count do
                local e = grantOne(pool, member)
                if e then
                    gave = gave + 1
                    total = total + 1
                    SC.Log("gift: " .. tostring(e.stat) .. " (" .. tostring(e.rarity)
                        .. ") -> " .. tostring(member) .. " lv=" .. tostring(lv)
                        .. " x" .. tostring(gave) .. "/" .. tostring(count))
                end
            end
            if gave == 0 then
                SC.Log("gift: member " .. tostring(member) .. " lv=" .. tostring(lv) .. " gave 0")
            end
        end
    end
    SC.Log("gift: long rest done, items=" .. tostring(total))
    SC.SaveLog()
end
