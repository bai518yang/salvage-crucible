-- SalvageCrucible P1c debuff 链路（P3 预览版）。
--
-- 现在只实现设计 v3.2 §6 的"骨架"，效果本身仍是占位（状态只有 Armour(0)）：
--   * 大失败 → 随机一名可承载的队伍成员获得 1 条 debuff
--   * 每角色每天最多 6 条；不可重复（熔炉怨念除外，可叠 3 层）
--   * 熔炉怨念：+30%/层 大失败率，上限 +90%；抽到其它 debuff 时清零
--   * 长休：清空全部 debuff 与怨念层数
SC = SC or {}
SC.Debuffs = SC.Debuffs or {}

local C = SC.Consts
local GRUDGE = SC.GRUDGE_STATUS

-- 战斗类 debuff：本体 A 是角色界面的「重要特性」被动；每场战斗另挂 A*
-- 承载实际效果。旧存档的隐藏 A 状态会被迁移成被动后删除。
-- 注意：Osi.ApplyStatus 的 duration 单位是「秒」，BG3 一回合 = 6 秒。
local COMBAT_SUFFIX = "_C"
local COMBAT_TURNS = 5
local COMBAT_SECONDS = COMBAT_TURNS * 6
local FATAL_SECONDS = C.DEBUFF.FATAL_TURNS * 6   -- 10 回合 = 60 秒

local function charDebuffs(state, guid)
    local c = SC.State.Char(state, guid)
    if not c then return nil end
    if type(c.debuffs) ~= "table" then
        c.debuffs = { count = 0, ids = {} }
    end
    c.debuffs.count = tonumber(c.debuffs.count) or 0
    if type(c.debuffs.ids) ~= "table" then c.debuffs.ids = {} end
    c.grudge = tonumber(c.grudge) or 0
    return c
end

-- 本体 A 的可见展示：PassiveData（角色界面「重要特性」）。
local passiveWarned = {}

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function addPassive(guid, id)
    if not id then return false end
    if hasPassive(guid, id) then return true end
    local ok, err = pcall(Osi.AddPassive, guid, id)
    if not ok then
        local key = tostring(guid) .. "|" .. tostring(id)
        if not passiveWarned[key] then
            passiveWarned[key] = true
            SC.Log("debuff: AddPassive failed " .. tostring(id)
                .. " -> " .. tostring(guid) .. " err=" .. tostring(err))
        end
    end
    return ok
end

local function removePassive(guid, id)
    if not id then return end
    if hasPassive(guid, id) then
        pcall(Osi.RemovePassive, guid, id)
    end
end

-- 该角色拥有哪个元素变体（#1 元素咒印）；没有则 nil。
local function elementOf(guid, d)
    if type(d.elements) ~= "table" then return nil end
    for _, e in ipairs(d.elements) do
        if hasPassive(guid, e.passive) then return e end
    end
    return nil
end

-- 按模板给/查/删物品（#17 的献祭容器）。ScanItems 只读直挂背包。
function SC.Debuffs.HasItemTpl(guid, tpl)
    if not guid or not tpl then return false end
    local ok, items = pcall(SC.Crucible.ScanItems, guid)
    if not ok or type(items) ~= "table" then return false, nil end
    for _, it in ipairs(items) do
        if it.tpl == tpl then return true, it.uuid end
    end
    return false, nil
end

function SC.Debuffs.AddItemTpl(guid, tpl)
    if not guid or not tpl then return end
    if SC.Debuffs.HasItemTpl(guid, tpl) then return end
    if not SC.CreateItemAtInventory then return end
    local ok, item = pcall(SC.CreateItemAtInventory, tpl, guid)
    SC.Log("debuff: item grant " .. tostring(tpl) .. " -> " .. tostring(guid)
        .. " ok=" .. tostring(ok) .. " item=" .. tostring(item))
end

function SC.Debuffs.RemoveItemTpl(guid, tpl)
    if not guid or not tpl then return end
    local ok, items = pcall(SC.Crucible.ScanItems, guid)
    if not ok or type(items) ~= "table" then return end
    for _, it in ipairs(items) do
        if it.tpl == tpl then pcall(Osi.RequestDelete, it.uuid) end
    end
end

-- 施加本体：元素变体 → 随机一个元素被动；普通被动 → 可见被动；其余 → 旧状态。
local function applyBody(guid, pick)
    if type(pick.elements) == "table" and #pick.elements > 0 then
        local e = pick.elements[math.random(#pick.elements)]
        local ok = addPassive(guid, e.passive)
        return ok, e
    elseif pick.passive then
        local ok = addPassive(guid, pick.passive)
        -- #17：本体被动挂上后补发专属动作与献祭容器（AddSpell 幂等；物品按模板查重）
        if ok then
            if pick.spell then pcall(Osi.AddSpell, guid, pick.spell, 1, 1) end
            if pick.item then SC.Debuffs.AddItemTpl(guid, pick.item) end
        end
        return ok, nil
    end
    local ok = pcall(Osi.ApplyStatus, guid, pick.id, -1)
    return ok, nil
end

-- 该角色是否拥有某条 debuff：被动/元素走后可见被动，纯状态（#12 等）走旧状态判定。
-- 已实现 debuff 不再兼容旧的隐藏 A 状态；用户使用干净存档。
function SC.Debuffs.Owns(guid, d)
    guid = SC.NormCharId(guid) or guid
    if not guid or type(d) ~= "table" then return false end
    if d.passive then return hasPassive(guid, d.passive) end
    if type(d.elements) == "table" then return elementOf(guid, d) ~= nil end
    return SC.Persist.Has(guid, d.id)
end

function SC.Debuffs.Count(state, guid)
    local c = charDebuffs(state, guid)
    return c and c.debuffs.count or 0
end

-- 大失败率 = 基础值 + 怨念层数 × 30%，上限 95%
function SC.Debuffs.FailChance(state, guid)
    local c = charDebuffs(state, guid)
    local g = c and c.grudge or 0
    local base = C.DRAW.FAIL_CHANCE
    local p = base + (C.DEBUFF.GRUDGE_STEP / 100) * g
    if p > 0.95 then p = 0.95 end
    return p, g
end

-- 给随机一名可承载的队员挂 1 条 debuff
-- 注意：只有真的失败才调用这里；被转运护符取消的失败不会进本函数，
-- 因此不会挂 debuff、也不会清空熔炉怨念层数。
-- actorGuid：本次献祭使用者。熔炉怨念只给他（其他人没有献祭技能，拿了也没用）。
function SC.Debuffs.ApplyOne(state, actorGuid)
    local members = SC.PartyMembers()

    local cand = {}
    for _, m in ipairs(members) do
        local c = charDebuffs(state, m)
        if c and c.debuffs.count < C.DEBUFF.DAILY_CAP then
            cand[#cand + 1] = m
        end
    end
    if #cand == 0 then
        SC.Log("debuff: nobody can carry one (daily cap)")
        return nil
    end
    local member = cand[math.random(#cand)]
    local actorIsCandidate = false
    if actorGuid then
        for _, m in ipairs(cand) do
            if m == actorGuid then actorIsCandidate = true end
        end
    end
    local c = charDebuffs(state, member)

    local pool = {}
    for _, d in ipairs(SC.DEBUFFS) do
        local owned = c.debuffs.ids[d.id] == true
        if d.id == GRUDGE then
            -- 怨念不进 ids：可叠层，满 3 层后移出池
            if c.grudge < C.DEBUFF.GRUDGE_MAX_STACK then
                pool[#pool + 1] = d
            end
        elseif not owned then
            pool[#pool + 1] = d
        end
    end
    if #pool == 0 then
        SC.Log("debuff: empty pool for " .. member)
        return nil
    end
    local pick = pool[math.random(#pool)]
    -- 熔炉怨念：只给本次献祭的使用者
    if pick.id == GRUDGE then
        if not actorIsCandidate then
            SC.Log("debuff: grudge skipped (sacrifice actor at daily cap)")
            return nil
        end
        member = actorGuid
    end
    local ok, elem = applyBody(member, pick)
    if not ok then
        SC.Log("debuff: apply failed " .. tostring(pick.id))
        return nil
    end

    c.debuffs.count = c.debuffs.count + 1
    if pick.id == GRUDGE then
        SC.State.SetGrudge(state, member, (tonumber(c.grudge) or 0) + 1)
        SC.Log("debuff: grudge -> stack " .. tostring(c.grudge) .. " on " .. member)
    else
        c.debuffs.ids[pick.id] = true
        if c.grudge > 0 then
            SC.Log("debuff: grudge cleared (was " .. tostring(c.grudge) .. ")")
        end
        SC.State.SetGrudge(state, member, 0)
        SC.Log("debuff: " .. tostring(pick.id)
            .. (elem and (" element=" .. tostring(elem.element)) or "")
            .. " -> " .. member
            .. " (" .. tostring(c.debuffs.count) .. "/" .. tostring(C.DEBUFF.DAILY_CAP) .. ")")
    end
    -- 提示统一由献祭流程汇总成一条消息框（设计：一次操作只弹一个框）
    SC.State.Save(state)
    return member, pick.id
end

-- debuff 编号 → 显示名（给汇总消息用）
function SC.Debuffs.NameOf(id)
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id == id then return SC.Text(d.name, id) end
    end
    return tostring(id)
end

-- ---------------------------------------------------------------------------
-- 致命升级标记（设计 §6.5）：隐藏状态 SCR_FATAL_DB_01..11，随存档保留，长休清除
-- ---------------------------------------------------------------------------
function SC.Debuffs.FatalStatus(id)
    return (tostring(id):gsub("^SCR_DB_", "SCR_FATAL_DB_"))
end

function SC.Debuffs.IsFatal(guid, id)
    guid = SC.NormCharId(guid) or guid
    return SC.Persist.Has(guid, SC.Debuffs.FatalStatus(id))
end

function SC.Debuffs.SetFatal(guid, id, on)
    guid = SC.NormCharId(guid) or guid
    local sid = SC.Debuffs.FatalStatus(id)
    if on then
        local ok, err = pcall(Osi.ApplyStatus, guid, sid, -1)
        if not ok then
            SC.Log("fatal: SetFatal failed " .. sid .. " -> " .. tostring(guid)
                .. " err=" .. tostring(err))
        end
        return ok
    end
    local ok, err = pcall(Osi.RemoveStatus, guid, sid)
    if not ok then
        SC.Log("fatal: ClearFatal failed " .. sid .. " -> " .. tostring(guid)
            .. " err=" .. tostring(err))
    end
    return ok
end

-- 给指定成员施加指定 debuff（致命 Priority 4 用）：不做每日上限检查，仍不可重复。
function SC.Debuffs.ApplyTo(state, member, id)
    member = SC.NormCharId(member) or member
    if not member then return false, "no member" end
    local pick = nil
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id == id then pick = d break end
    end
    if not pick then return false, "unknown debuff " .. tostring(id) end
    if SC.Debuffs.Owns(member, pick) then return false, "already owned" end
    local c = charDebuffs(state, member)
    if not c then return false, "no char state" end
    local ok, elem = applyBody(member, pick)
    if not ok then return false, "apply failed" end
    c.debuffs.count = c.debuffs.count + 1
    c.debuffs.ids[pick.id] = true
    SC.State.SetGrudge(state, member, 0)
    SC.State.Save(state)
    SC.Log("fatal: granted " .. tostring(pick.id)
        .. (elem and (" element=" .. tostring(elem.element)) or "")
        .. " -> " .. tostring(member))
    return true, elem
end

-- 长休清空（不依赖记录，直接扫全部 20 条 + 战斗期 A*，防止旧存档残留）
function SC.Debuffs.Clear(state, guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local c = charDebuffs(state, guid)
    for _, d in ipairs(SC.DEBUFFS) do
        pcall(Osi.RemoveStatus, guid, d.id)
        if d.combat then
            pcall(Osi.RemoveStatus, guid, d.id .. COMBAT_SUFFIX)
            pcall(Osi.RemoveStatus, guid, SC.Debuffs.FatalStatus(d.id))
        end
        if d.passive then
            removePassive(guid, d.passive)
        end
        -- #17 的专属动作、#18 的孤立/载体等辅助状态
        if d.spell then pcall(Osi.RemoveSpell, guid, d.spell, 1) end
        if d.item then SC.Debuffs.RemoveItemTpl(guid, d.item) end
        if type(d.aux) == "table" then
            for _, sid in ipairs(d.aux) do pcall(Osi.RemoveStatus, guid, sid) end
        end
        if type(d.elements) == "table" then
            for _, e in ipairs(d.elements) do
                removePassive(guid, e.passive)
                pcall(Osi.RemoveStatus, guid, e.status)
            end
        end
    end
    if c then
        c.debuffs = { count = 0, ids = {} }
        SC.State.SetGrudge(state, guid, 0)
    end
    SC.State.Save(state)
    SC.Log("debuff: cleared on " .. guid)
end

-- 长休：清空「所有」队伍成员的 debuff（含营地看家、不在随行队伍的成员）。
-- UserCharacterLongRested 只对出战队员各触发一次，营地看家的队友不会触发，
-- 所以这里不看事件角色，统一扫 SC.PartyMembers() + state.chars（后者兜底枚举失败/已不在队伍的角色）。
function SC.Debuffs.ClearAll(state, why)
    local list, seen = {}, {}
    local function add(g)
        g = SC.NormCharId(g)
        if g and not seen[g] then
            seen[g] = true
            list[#list + 1] = g
        end
    end
    local okM, members = pcall(SC.PartyMembers)
    if okM and type(members) == "table" then
        for _, g in ipairs(members) do add(g) end
    else
        SC.Log("debuff: ClearAll PartyMembers failed " .. tostring(members))
    end
    for g in pairs((type(state) == "table" and state.chars) or {}) do add(g) end
    local n = 0
    for _, g in ipairs(list) do
        local okC, err = pcall(SC.Debuffs.Clear, state, g)
        if okC then
            n = n + 1
        else
            SC.Log("debuff: ClearAll failed " .. g .. " err=" .. tostring(err))
        end
    end
    SC.Log("debuff: cleared all n=" .. tostring(n) .. " why=" .. tostring(why))
end

-- ---------------------------------------------------------------------------
-- A* 战斗期状态管理（设计 §6.1）
-- 本体 A = 角色界面被动；战斗类在每场战斗开始时挂 A*（5 回合），脱战移除。
--
-- 只由 EnteredCombat / LeftCombat 两个 Osiris 事件驱动，没有轮询、没有读档补挂：
--   * EnteredCombat → ApplyCombat：初次进战、中途加入都在这里挂 A*（只加不删）
--   * LeftCombat    → RemoveCombat：脱战摘掉全部 A*（只删不加）
--   * 战斗中读档：EnteredCombat 不触发；A* 随存档保留。存档里已经到期/不存在
--     就保持不存在，绝不补挂（等下一场战斗的 EnteredCombat 再挂）。
--   * 读档/升级后的被动补挂走 SyncPassivesAll（只碰 A，不碰 A*）。
-- ---------------------------------------------------------------------------
local function hasStatus(guid, id)
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and tonumber(v) == 1 then return true end
    ok, v = pcall(Osi.HasAppliedStatus, guid, id)
    return ok and tonumber(v) == 1
end

local function statusDefined(id)
    local ok, st = pcall(Ext.Stats.Get, id)
    return ok and st ~= nil
end

local missingLogged = {}

function SC.Debuffs.CombatStatus(id)
    return tostring(id) .. COMBAT_SUFFIX
end

-- 挂一条 A*（内部实现）：stats 缺失时只记一次日志；400ms 后补一条时长诊断。
-- seconds 可选：致命升级的该 debuff 用 60 秒（10 回合），其余用 30 秒。
local function applyAStar(guid, cid, why, seconds)
    seconds = tonumber(seconds) or COMBAT_SECONDS
    if not statusDefined(cid) then
        if not missingLogged[cid] then
            missingLogged[cid] = true
            SC.Log("debuff: A* missing stats " .. cid .. " (skipped)")
        end
        return false
    end
    local okA, errA = pcall(Osi.ApplyStatus, guid, cid, seconds)
    SC.Log("debuff: A* apply " .. cid .. " -> " .. guid
        .. " turns=" .. tostring(math.floor(seconds / 6 + 0.5))
        .. " sec=" .. tostring(seconds)
        .. " ok=" .. tostring(okA)
        .. (okA and "" or (" err=" .. tostring(errA)))
        .. " why=" .. tostring(why))
    Ext.Timer.WaitFor(400, function()
        local okT, t = pcall(Osi.GetStatusTurns, guid, cid)
        local okL, life = pcall(Osi.GetStatusCurrentLifetime, guid, cid)
        SC.Log("debuff: A* duration " .. cid
            .. " turns=" .. tostring(okT and t or "?")
            .. " life=" .. tostring(okL and life or "?"))
    end)
    return okA
end

-- 进战（含中途加入）：只给"已拥有、且该 debuff 需要 A*"的角色补挂 A*。
-- 已存在的 A* 不刷新（保留剩余时长）；这里不做任何摘除。
function SC.Debuffs.ApplyCombat(guid, why)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local state = SC.State.Load()
    local c = charDebuffs(state, guid)
    if not c then return end
    for _, d in ipairs(SC.DEBUFFS) do
        if d.combat and c.debuffs.ids[d.id] == true then
            local secs = SC.Debuffs.IsFatal(guid, d.id) and FATAL_SECONDS or COMBAT_SECONDS
            if type(d.elements) == "table" then
                local elem = elementOf(guid, d)
                if elem and not hasStatus(guid, elem.status) then
                    applyAStar(guid, elem.status, why, secs)
                end
            else
                local cid = d.id .. COMBAT_SUFFIX
                if not hasStatus(guid, cid) then
                    applyAStar(guid, cid, why, secs)
                end
            end
        end
    end
end

-- 脱战：摘掉该角色身上全部 A*。不看 debuff 记录，只看状态在不在，
-- 事件漏摘/旧存档残留也能清掉；这里不做任何补挂。
function SC.Debuffs.RemoveCombat(guid, why)
    guid = SC.NormCharId(guid)
    if not guid then return end
    for _, d in ipairs(SC.DEBUFFS) do
        if d.combat then
            if type(d.elements) == "table" then
                for _, e in ipairs(d.elements) do
                    if hasStatus(guid, e.status) then
                        pcall(Osi.RemoveStatus, guid, e.status)
                        SC.Log("debuff: A* remove " .. tostring(e.status)
                            .. " from " .. guid .. " why=" .. tostring(why))
                    end
                end
            else
                local cid = d.id .. COMBAT_SUFFIX
                if hasStatus(guid, cid) then
                    pcall(Osi.RemoveStatus, guid, cid)
                    SC.Log("debuff: A* remove " .. cid
                        .. " from " .. guid .. " why=" .. tostring(why))
                end
            end
        end
    end
end

-- 可见本体被动：拥有隐藏 A 时补挂；不再拥有时移除。
-- 读档/升级/洗点后由 SyncPassivesAll 兜底（Init.lua 的 LevelGameplayStarted），
-- 长休由 Clear 处理；这里只碰 A，不碰 A*。
function SC.Debuffs.SyncPassives(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local state = SC.State.Load()
    local c = charDebuffs(state, guid)
    if not c then return end
    for _, d in ipairs(SC.DEBUFFS) do
        local owned = c.debuffs.ids[d.id] == true
        if type(d.elements) == "table" then
            local elem = elementOf(guid, d)
            if owned then
                if not elem then
                    elem = d.elements[math.random(#d.elements)]
                    if addPassive(guid, elem.passive) then
                        SC.Log("debuff: element passive " .. tostring(elem.passive)
                            .. " -> " .. guid .. " (element=" .. tostring(elem.element) .. ")")
                    end
                end
                -- 只保留一个元素被动
                if elem then
                    for _, e in ipairs(d.elements) do
                        if e ~= elem then removePassive(guid, e.passive) end
                    end
                end
            else
                for _, e in ipairs(d.elements) do
                    removePassive(guid, e.passive)
                end
            end
        elseif d.passive then
            local has = hasPassive(guid, d.passive)
            if owned and not has then
                addPassive(guid, d.passive)
            elseif (not owned) and has then
                removePassive(guid, d.passive)
                SC.Log("debuff: passive removed " .. tostring(d.passive)
                    .. " from " .. guid)
            end
            -- #17 的专属动作：读档/升级后补发，不再拥有时移除
            if d.spell then
                if owned then
                    pcall(Osi.AddSpell, guid, d.spell, 1, 1)
                else
                    pcall(Osi.RemoveSpell, guid, d.spell, 1)
                end
            end
            -- #17 的献祭容器：读档/升级后补发/移除
            if d.item then
                if owned then
                    SC.Debuffs.AddItemTpl(guid, d.item)
                else
                    SC.Debuffs.RemoveItemTpl(guid, d.item)
                end
            end
        end
    end
end

-- 只同步被动（A）：读档/升级/过图后补挂/移除本体被动，绝不补挂 A*。
-- Init.lua 的 onLevelStarted 应调用本函数（旧的 SyncAll 会把 A* 重新挂上）。
function SC.Debuffs.SyncPassivesAll(why)
    for _, guid in ipairs(SC.PartyMembers()) do
        pcall(SC.Debuffs.SyncPassives, guid)
    end
    SC.Log("debuff: passives synced why=" .. tostring(why))
end

-- 兼容旧调用：Init.lua 改成 SyncPassivesAll 之前，level+3s 调到的仍是这里；
-- 现在它也只剩被动同步，不会重新挂 A*。
SC.Debuffs.SyncAll = SC.Debuffs.SyncPassivesAll

-- A* 只由进入/离开战斗两个事件驱动：没有轮询，也没有读档/过图补挂。
-- 读档时 A* 随存档保留；存档里已到期/不存在就保持不存在。
function SC.Debuffs.Install()
    if SC.Debuffs.installed then return end
    SC.Debuffs.installed = true
    local function sub(name, arity, fn)
        local ok, err = pcall(function()
            Ext.Osiris.RegisterListener(name, arity, "after", fn)
        end)
        SC.Log("debuff: listener " .. name .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end
    -- 进战事件本身就是"该挂 A*"的信号；不再等 150ms 去读 IsInCombat，
    -- 避免 EnteredCombat / LeftCombat 的延迟回调在短战斗里乱序执行。
    sub("EnteredCombat", 2, function(obj)
        local ok, err = pcall(SC.Debuffs.ApplyCombat, obj, "entered")
        if not ok then SC.Log("debuff: entered handler error " .. tostring(err)) end
        SC.SaveLog()
    end)
    sub("LeftCombat", 2, function(obj)
        local ok, err = pcall(SC.Debuffs.RemoveCombat, obj, "left")
        if not ok then SC.Log("debuff: left handler error " .. tostring(err)) end
        SC.SaveLog()
    end)
    SC.Log("debuff: A* manager installed (events only; no poll)")
end

return SC.Debuffs
