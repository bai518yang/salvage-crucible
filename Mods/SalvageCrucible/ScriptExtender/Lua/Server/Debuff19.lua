-- 贪婪咒印（#19，设计 v3.2 §6.4）
--
-- 设计：拾取金币时 25% 概率受到 3D10 范围伤害（5m，波及队友；不伤中立/友好 NPC；
-- 仅战斗外触发）。类型=全天：本体只有可见被动 A（SCR_PB_DB_19），无 A*。
--
-- 实现（2026-12-03 验收后清理版）：
--   * 唯一读数 = 全队「金币物品」总额：SC.Crucible.ScanItems + SC.IsGoldStack +
--     SC.StackAmount，对 SC.PartyMembers() 全员求和。任一 owner 的读数增加即判定。
--   * 1 秒轮询（有 owner）/ 3 秒空转（无 owner，只查 HasPassive）——没有「被动被
--     添加/移除」的 Osiris 事件，只能周期检查（prompt 规则 14）。
--   * 增加后：战斗外 + 不在交易抑制窗口（TradeEnds 后 5 秒）+ 25% →
--     owner 与 5m 内队伍成员逐个挂原生载体 SCR_DB_19_HIT3D10
--     （OnApplyFunctors "DealDamage(3d10,Force,Magical)"）。
--   * SessionLoaded 清空基线，避免读档拿上一局的金币值做差。
--
-- 注意：Ext.Osiris.RegisterListener 注册失败不会抛错（BG3SE 内部只打 OsiError），
--       所以 listener 行的 ok=true 只代表 pcall 没异常。
SC = SC or {}
SC.Debuff19 = SC.Debuff19 or {}

local PASSIVE = "SCR_PB_DB_19"
local CARRIER = "SCR_DB_19_HIT3D10"
local CHANCE = 0.25
local RADIUS = 5.0

local POLL_ACTIVE_MS = 1000      -- 有 owner：1 秒
local POLL_IDLE_MS = 3000        -- 无 owner：3 秒空转（只查 HasPassive）
local TRADE_SUPPRESS_MS = 5000   -- TradeEnds 后 5 秒内不判定

local lastItems = {}             -- owner guid -> 上次全队金币物品总额
local suppressUntil = 0          -- 交易抑制窗口（monotonic ms）
local warned = {}

local function log(s)
    SC.Log("debuff19: " .. tostring(s))
    SC.SaveLog()
end

local function warnOnce(k, s)
    if warned[k] then return end
    warned[k] = true
    log(s)
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return string.sub(tostring(v), 1, 8)
end

local function nowMs()
    local t = 0
    pcall(function() t = tonumber(Ext.Timer.MonotonicTime()) or 0 end)
    return t
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

-- true / false / nil(读不到)
local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    if not ok then return nil end
    return tonumber(v) == 1
end

local function statsDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

-- ---------------------------------------------------------------------------
-- 金币物品：某角色背包里所有「金币堆」的 StackAmount 之和（nil = 扫描失败）
-- ---------------------------------------------------------------------------
local function scanGold(guid)
    if not (SC.Crucible and type(SC.Crucible.ScanItems) == "function") then
        warnOnce("noscangold", "SC.Crucible.ScanItems 不可用：金币物品读数关闭")
        return nil
    end
    local ok, items = pcall(SC.Crucible.ScanItems, guid)
    if not ok or type(items) ~= "table" then
        warnOnce("scangold", "ScanItems failed: " .. tostring(items))
        return nil
    end
    local total = 0
    for _, it in ipairs(items) do
        local okG, gold = pcall(SC.IsGoldStack, it.uuid, it.handle)
        if okG and gold then
            local okS, amt = pcall(SC.StackAmount, it.uuid)
            if okS then total = total + (tonumber(amt) or 0) end
        end
    end
    return total
end

-- 全队金币物品总额（任一成员扫描失败 → nil，本轮不判定，避免总额抖动误触发）
local function partyGoldItems(members)
    local total, count = 0, 0
    for _, m in ipairs(members or {}) do
        local t = scanGold(m)
        if t == nil then return nil end
        total = total + t
        count = count + 1
    end
    if count == 0 then return nil end
    return total
end

-- ---------------------------------------------------------------------------
-- 目标：owner 本人 + 5m 内队伍成员（三维距离，米；读不到距离按「远」排除）
-- ---------------------------------------------------------------------------
local function targetsFor(owner)
    local targets = { { guid = owner, d = 0 } }
    local okM, members = pcall(SC.PartyMembers)
    if not okM or type(members) ~= "table" then
        warnOnce("nomembers", "SC.PartyMembers failed: " .. tostring(members))
        return targets
    end
    for _, m in ipairs(members) do
        if m ~= owner then
            local okD, d = pcall(Osi.GetDistanceTo, owner, m)
            d = okD and tonumber(d) or nil
            if d and d >= 0 and d <= RADIUS then
                targets[#targets + 1] = { guid = m, d = d }
            end
        end
    end
    return targets
end

local function hitTargets(owner, roll)
    local targets = targetsFor(owner)
    log(string.format("trigger owner=%s roll=%.3f chance=%.2f targets=%d",
        shortGuid(owner), roll, CHANCE, #targets))
    for _, t in ipairs(targets) do
        local ok, err = pcall(Osi.ApplyStatus, t.guid, CARRIER, 1, 1, owner)
        log(string.format("hit target=%s d=%.2f ok=%s%s",
            shortGuid(t.guid), t.d, tostring(ok), ok and "" or (" err=" .. tostring(err))))
    end
end

-- ---------------------------------------------------------------------------
-- 轮询主体
-- ---------------------------------------------------------------------------
-- 一次 SC.PartyMembers() 同时得到「owner 列表」和「全员列表」
local function partyAndOwners()
    local owners, members = {}, {}
    local ok, list = pcall(SC.PartyMembers)
    if not ok or type(list) ~= "table" then
        warnOnce("members", "SC.PartyMembers failed: " .. tostring(list))
        return owners, members
    end
    for _, m in ipairs(list) do members[#members + 1] = m end
    for _, m in ipairs(list) do
        if hasPassive(m, PASSIVE) then owners[#owners + 1] = m end
    end
    return owners, members
end

local function checkOwner(guid, items)
    if items == nil then return end

    local last = lastItems[guid]
    if last == nil then
        lastItems[guid] = items
        log(string.format("gold baseline owner=%s items=%s",
            shortGuid(guid), tostring(items)))
        return
    end

    if items <= last then
        -- 减少（卖出/消费）只更新基线；相等不做事
        if items < last then lastItems[guid] = items end
        return
    end

    local delta = items - last
    lastItems[guid] = items
    log(string.format("gold poll owner=%s delta=+%s items=%s",
        shortGuid(guid), tostring(delta), tostring(items)))

    local combat = inCombat(guid)
    if combat == nil then
        log("skip combat-unknown owner=" .. shortGuid(guid))
        return
    end
    if combat then
        log("skip in-combat owner=" .. shortGuid(guid))
        return
    end

    local now = nowMs()
    if now > 0 and suppressUntil > now then
        log("skip trade-window owner=" .. shortGuid(guid))
        return
    end

    local roll = math.random()
    if roll >= CHANCE then
        log(string.format("roll=%.3f miss owner=%s", roll, shortGuid(guid)))
        return
    end

    hitTargets(guid, roll)
end

local function pollLoop()
    local n = 0
    local ok, err = pcall(function()
        local owners, members = partyAndOwners()
        n = #owners

        -- 清掉「已经不拥有」的基线：否则长休掉 debuff、隔天重新获得时会拿旧值做差
        local keep = {}
        for _, g in ipairs(owners) do keep[g] = true end
        for g in pairs(lastItems) do
            if not keep[g] then lastItems[g] = nil end
        end

        -- 金币物品总额每轮只扫一次，所有 owner 共用
        local items = nil
        if n > 0 then items = partyGoldItems(members) end

        for _, guid in ipairs(owners) do
            pcall(checkOwner, guid, items)
        end
    end)
    if not ok then log("poll error " .. tostring(err)) end
    Ext.Timer.WaitForRealtime(n > 0 and POLL_ACTIVE_MS or POLL_IDLE_MS, pollLoop)
end

-- ---------------------------------------------------------------------------
-- 交易抑制：TradeEnds 后 5 秒内不判定
-- ---------------------------------------------------------------------------
local function onTradeEnds(...)
    suppressUntil = nowMs() + TRADE_SUPPRESS_MS
    log(string.format("trade end -> suppress %ds (n=%d)",
        math.floor(TRADE_SUPPRESS_MS / 1000), select("#", ...)))
end

-- arity 1/2/3 依次试，成功即止。
-- 注意：BG3SE 对不存在的 arity 不会抛错（只打 OsiError），所以这里的 ok 只代表
-- pcall 没异常；若实测 TradeEnds 从不触发（日志没有 trade end 行），改这里的顺序。
local function registerTradeEnds()
    for _, a in ipairs({ 1, 2, 3 }) do
        local ok, err = pcall(Ext.Osiris.RegisterListener, "TradeEnds", a, "after", onTradeEnds)
        log(string.format("listener TradeEnds/%d ok=%s%s", a, tostring(ok),
            ok and "" or (" err=" .. tostring(err))))
        if ok then return a end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- 安装
-- ---------------------------------------------------------------------------
function SC.Debuff19.Install()
    if SC.Debuff19.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff19.installed = true

    -- stats 可能还没加载完：延迟 8 秒自检（只影响日志）
    Ext.Timer.WaitForRealtime(8000, function()
        if not statsDefined(PASSIVE) then
            warnOnce("nopassive", "missing stats " .. PASSIVE .. "（owner 检测会一直失败）")
        end
        if not statsDefined(CARRIER) then
            warnOnce("nocarrier", "missing stats " .. CARRIER .. "（触发时会跳过）")
        end
    end)

    local arity = registerTradeEnds()

    -- 读档清空基线，避免拿上一局的金币值做差
    pcall(function()
        Ext.Events.SessionLoaded:Subscribe(function()
            lastItems = {}
            suppressUntil = 0
            log("session loaded: gold baselines cleared")
        end)
    end)

    log(string.format("install poll=%d/%dms carrier=%s chance=%.2f tradeEnds=%s",
        POLL_ACTIVE_MS, POLL_IDLE_MS, CARRIER, CHANCE, tostring(arity)))
    Ext.Timer.WaitForRealtime(2000, pollLoop)
end

return SC.Debuff19
