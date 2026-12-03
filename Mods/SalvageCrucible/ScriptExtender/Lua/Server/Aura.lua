-- 元素斗篷（#18）/ 生机共鸣（#19）共用的光环控制。
--
-- 状态本身在 stats 里（SC_Aura.txt，由 t291_gen_perms.py 生成）：
--   #18 SCR_AURA_18_<Element>（AuraRadius 3，把伤害状态施加给除自己外的单位）
--   #19 SCR_AURA_19（AuraRadius 18，给队友施加治疗状态；自己也靠它自己的 TickFunctors 回血）
-- 本模块只负责「什么时候挂/摘光环状态」。
--
-- 性能要点（0.37.0）：
--   * 队伍成员列表缓存 2 秒（原来每秒做一次全量 ECS 查询）
--   * "拥有哪条元素被动 / 是否有 #19 / 身上挂着哪条光环" 三项事实每 30 次轮询才重算，
--     发放永久 buff、长休时由 SC.Aura.Invalidate 立刻作废
--   * #19 由 StatusApplied 事件启动，只有"正在演奏"的角色才每秒查演奏状态；
--     没持有 #18 的角色在轮询里是 0 次引擎调用
SC = SC or {}
SC.Aura = SC.Aura or {}

local POLL_MS = 1000
local CACHE_POLLS = 30        -- 事实缓存有效期（轮询次数）
local MEMBER_TTL_MS = 2000    -- 队伍列表缓存
local PERF_MAX_MS = 600000    -- 演奏标记兜底上限（读不到结束状态时防止无限回血）

SC.Aura.on = SC.Aura.on or {}      -- "guid:idx" -> 我们施加的光环 id
SC.Aura.cool = SC.Aura.cool or {}  -- "guid:idx" -> 防止重复施加
SC.Aura.perf = SC.Aura.perf or {}  -- guid -> true：正在演奏
SC.Aura.cache = SC.Aura.cache or {}
SC.Aura.polls = 0

-- 原版「正在演奏」状态（Shared.pak 的 PERFORM_*，StatusPropertyFlags 含
-- Performing / UnsheathInstrument）：演奏开始挂上、停止或被中断时移除。
local PERFORM_STATUSES = {
    "PERFORM_POSITIVE",
    "PERFORM_NEGATIVE",
    "PERFORM_POSITIVE_THEPOWER",
    "PERFORM_POSITIVE_STARGAZING",
    "PERFORM_POSITIVE_BARDDANCE",
    "SCR_RESONANCE_PERFORM",
}

local function keyFor(guid, idx)
    return tostring(guid) .. ":" .. tostring(idx)
end

local function designOf(idx)
    for _, d in ipairs((SC.Perms or {}).blue or {}) do
        if d.idx == idx then return d end
    end
    return nil
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

-- true / false，接口不可用返回 nil
local function present(guid, id)
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and v ~= nil then return tonumber(v) == 1 end
    ok, v = pcall(Osi.HasAppliedStatus, guid, id)
    if ok and v ~= nil then return tonumber(v) == 1 end
    return nil
end

local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    return ok and tonumber(v) == 1
end

-- 队伍成员列表（缓存 2 秒）
function SC.Aura.Members()
    local m = SC.Aura.members
    if m and m.valid then return m.list end
    local list = SC.PartyMembers()
    SC.Aura.members = { list = list, valid = true }
    Ext.Timer.WaitFor(MEMBER_TTL_MS, function()
        if SC.Aura.members then SC.Aura.members.valid = false end
    end)
    return list
end

-- 作废事实缓存（发放永久 buff / 长休后调用）；不传 guid = 全部作废
function SC.Aura.Invalidate(guid)
    if guid then
        SC.Aura.cache[SC.NormCharId(guid) or tostring(guid)] = nil
    else
        SC.Aura.cache = {}
    end
end

-- 该角色使用的光环槽位（1..count）：按队伍序号分配，保证不同角色用不同的一套状态 id，
-- 这样两个人生机共鸣同时演奏时治疗才会叠加（同 StackId 的状态不会叠加）。
function SC.Aura.SlotFor(guid, count)
    if not count or count < 1 then return 1 end
    SC.Aura.slots = SC.Aura.slots or {}
    local cached = SC.Aura.slots[guid]
    if cached and cached <= count then return cached end
    local list = SC.Aura.Members()
    local slot
    for i, g in ipairs(list) do
        if g == guid then slot = ((i - 1) % count) + 1 end
    end
    if not slot then
        local seed = tonumber(tostring(guid):sub(1, 2), 16) or 0
        slot = (seed % count) + 1
    end
    SC.Aura.slots[guid] = slot
    return slot
end

-- 三项事实每 CACHE_POLLS 次轮询（或被 Invalidate）才重算一次：
--   c.elem    当前元素条目（false = 没有 #18）
--   c.aura18  身上挂着的 #18 光环 id（false = 没有）
--   c.has19   是否有 #19 被动
--   c.aura19  身上是否挂着 #19 光环
local function facts(guid)
    local c = SC.Aura.cache[guid]
    if c and (SC.Aura.polls - c.born) < CACHE_POLLS then return c end
    c = { born = SC.Aura.polls }
    local d18 = designOf(17)
    if d18 then
        c.elem = false
        for _, e in ipairs(d18.elements or {}) do
            if hasPassive(guid, e.id) then c.elem = e break end
        end
        c.aura18 = false
        c.slot18 = SC.Aura.SlotFor(guid, d18.slots or 1)
        if c.elem then
            local want = c.elem.auraPrefix .. c.slot18
            if present(guid, want) == true then
                c.aura18 = want
            else
                -- 槽位可能因队伍顺序变化而变：扫一遍本元素的槽位，把残留那条找出来（每 CACHE_POLLS 次才做）
                for k = 1, (d18.slots or 1) do
                    local id = c.elem.auraPrefix .. k
                    if present(guid, id) == true then c.aura18 = id break end
                end
            end
        end
    end
    local d19 = designOf(18)
    if d19 then
        if d19.levels and d19.levels[1] then
            c.has19 = hasPassive(guid, d19.levels[1].id)
        end
        c.aura19 = false
        for _, id in ipairs(d19.auras or {}) do
            if present(guid, id) == true then c.aura19 = id break end
        end
    end
    SC.Aura.cache[guid] = c
    return c
end

-- #18 元素斗篷：战斗中挂光环，脱战摘掉
function SC.Aura.Sync(guid, why)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local d18 = designOf(17)
    if not d18 then return end
    local c = facts(guid)
    local key = keyFor(guid, 17)
    local worn = c.elem or nil

    -- 什么都没持有、也没残留光环：0 次引擎调用直接返回
    if not worn and not c.aura18 then return end

    local keep = (worn and inCombat(guid)) and (worn.auraPrefix .. c.slot18) or nil
    if c.aura18 and c.aura18 ~= keep then
        pcall(Osi.RemoveStatus, guid, c.aura18)
        SC.Log("aura18: remove " .. tostring(c.aura18) .. " why=" .. tostring(why))
        c.aura18 = false
        if SC.Aura.on[key] then SC.Aura.on[key] = nil end
        SC.SaveLog()
    end
    if not keep or c.aura18 == keep then return end
    if SC.Aura.cool[key] then return end
    SC.Aura.cool[key] = true
    Ext.Timer.WaitFor(5000, function() SC.Aura.cool[key] = nil end)
    pcall(Osi.ApplyStatus, guid, keep, -1)
    c.aura18 = keep
    SC.Aura.on[key] = keep
    SC.Log("aura18: apply " .. tostring(keep) .. " el=" .. tostring(worn.element)
        .. " why=" .. tostring(why))
    SC.SaveLog()
end

-- #19 生机共鸣：由演奏事件启动（见 OnPerform），演奏期间每秒确认是否结束。
-- 叠加：状态按 StackId 去重，所以每个持有者用**不同的一套**光环/治疗状态 id
-- （auras[1..4]，按队伍序号分配）→ 两个人同时演奏时受益者每回合回 4 点。
function SC.Aura.SyncBard(guid, why)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local d19 = designOf(18)
    local auras = d19 and d19.auras
    if not auras or #auras == 0 then return end
    local c = facts(guid)
    local key = keyFor(guid, 18)
    local keep = auras[SC.Aura.SlotFor(guid, #auras)]

    local function removeAura(tag)
        if c.aura19 then
            pcall(Osi.RemoveStatus, guid, c.aura19)
            SC.Log("aura19: remove " .. tostring(c.aura19) .. " why=" .. tostring(tag))
            c.aura19 = false
            if SC.Aura.on[key] then SC.Aura.on[key] = nil end
            SC.SaveLog()
        end
    end

    if not SC.Aura.perf[guid] then
        -- 不在演奏：只处理残留光环（读档前挂上的旧状态）
        if c.aura19 then removeAura(why) end
        return
    end
    if not c.has19 then
        SC.Aura.perf[guid] = nil
        removeAura("no-passive")
        return
    end

    -- 演奏期间才查演奏状态（最多 5 次）
    local act, readable = nil, false
    for _, st in ipairs(PERFORM_STATUSES) do
        local p = present(guid, st)
        if p == true then act = st break end
        if p ~= nil then readable = true end
    end
    if not act then
        if readable then
            -- 回合制切换时会短暂读不到演奏状态：连续 2 次轮询才判定结束，避免图标闪烁
            c.miss19 = (c.miss19 or 0) + 1
            if c.miss19 >= 2 then
                SC.Aura.perf[guid] = nil
                removeAura("perform-end")
            end
        end
        -- readable == false：接口读不到，保持现状（由 OnPerform 的 10 分钟上限兜底）
        return
    end
    c.miss19 = 0

    -- 方案 A：光环只在演奏者处于战斗中时挂。非战斗时保留 perf 标记（进战由轮询重挂），
    -- 已有光环摘掉；同时清掉 apply 冷却，保证“演奏中脱战再进战”能在 1 秒内重挂。
    if not inCombat(guid) then
        removeAura("not-in-combat")
        SC.Aura.cool[key] = nil
        return
    end

    if c.aura19 == keep then return end
    if c.aura19 then removeAura("slot-change") end
    if SC.Aura.cool[key] then return end
    SC.Aura.cool[key] = true
    Ext.Timer.WaitFor(5000, function() SC.Aura.cool[key] = nil end)
    pcall(Osi.ApplyStatus, guid, keep, -1)
    c.aura19 = keep
    SC.Aura.on[key] = keep
    SC.Log("aura19: apply " .. tostring(keep) .. " by=" .. tostring(act)
        .. " why=" .. tostring(why))
    SC.SaveLog()
end

-- 事件通道（只用于「开始」）：演奏状态出现 → 标记 + 立即挂光环
function SC.Aura.OnPerform(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local d19 = designOf(18)
    if not d19 or not d19.auras or #d19.auras == 0 then return end
    local c = facts(guid)
    if not c.has19 then
        SC.Log("aura19: perform but no passive")
        return
    end
    SC.Aura.perf[guid] = true
    Ext.Timer.WaitFor(PERF_MAX_MS, function()
        if SC.Aura.perf[guid] then
            SC.Aura.perf[guid] = nil
            SC.Log("aura19: perform flag expired (safety)")
            pcall(SC.Aura.SyncBard, guid, "perf-expired")
        end
    end)
    SC.Aura.SyncBard(guid, "perform-event")
end

function SC.Aura.SyncAll(why)
    for _, guid in ipairs(SC.Aura.Members()) do
        pcall(SC.Aura.Sync, guid, why)
        pcall(SC.Aura.SyncBard, guid, why)
    end
end

function SC.Aura.Start()
    if SC.Aura.started then return end
    SC.Aura.started = true
    local function step()
        SC.Aura.polls = SC.Aura.polls + 1
        if SC.Server and SC.Server.sessionLoaded then
            pcall(SC.Aura.SyncAll, "poll")
        end
        Ext.Timer.WaitFor(POLL_MS, step)
    end
    Ext.Timer.WaitFor(POLL_MS, step)
    SC.Log("Aura: poll started " .. tostring(POLL_MS) .. "ms (cached)")
end

return SC.Aura
