-- 狂饮暴食（#17）—— 献祭容器版（2026-12-03 改路线）
--
-- 设计 v3.2 §6.4 #17（用户确认口径）：全天；AC -10（不做下限夹取）；所有属性检定 -10
-- （不含豁免）；获得专属动作「献祭解除」：战斗外、不消耗动作，一次性扣除 ≥40 点补给并解除；
-- 不解除则持续到长休。
--
-- 路线（root 已把容器/stats/接线做完）：
--   * 施加 debuff 时 root 的 Debuffs.lua 会给角色 AddItemTpl(SC.GLUTTONY_SACK_TPL)
--     + AddSpell(Shout_SCR_DB17_Purge)；本模块只负责“点击 → 结算 → 解除”。
--   * 献祭容器 = 克隆 CONT_GEN_CampSupplySack 的 RootTemplate（ContainerContentFilterCondition
--     "IsSupply()"），所以只有营地补给能放进袋子——不用再扫角色背包/营地箱。
--   * 点击动作 → 标记状态 SCR_DB_17_CAST → StatusApplied(4) → 找到容器 → 逐件读补给值
--     → <40 弹提示（不消耗）；≥40 弹 Yes/No 确认（Osi.OpenMessageBoxYesNo 2 参）
--     → MessageBoxYesNoClosed(3) result==1 → 容器内先删选中的堆（按堆贪心）
--     → MoveAllItemsTo 把剩下的搬回背包 → 删袋 → Cure。
--   * 补给值来源：Osi.GetStatString → Osi.GetTemplate 去尾 uuid → ECS Data.StatsId，
--     取值 Ext.Stats.Get(sid).SupplyValue；取不到再查离线表 Shared/Data/SupplyValues.lua。
--   * 解除 = 移除被动 + RemoveItemTpl(容器) + 移除动作 + 删标记 + 清 state.debuffs.ids。
SC = SC or {}
SC.Debuff17 = SC.Debuff17 or {}

local PASSIVE = "SCR_PB_DB_17"
local SPELL = "Shout_SCR_DB17_Purge"
local MARK = "SCR_DB_17_CAST"
local DEBUFF_ID = "SCR_DB_17"

local NEED = 40              -- 解除所需补给点
local BUSY_MS = 1500         -- 防连点
local PENDING_TTL_MS = 60000 -- 确认框超时（没人点就丢弃计划）
local MAX_REGRANTS = 5       -- 每会话最多重发容器的次数（防接口异常时反复删建）

SC.Debuff17.PASSIVE = PASSIVE
SC.Debuff17.SPELL = SPELL
SC.Debuff17.MARK = MARK
SC.Debuff17.NEED = NEED

-- 文案句柄（root 已写进 loca_base.tsv；未生成时用下面的中文兜底）
local H = {
    need = "h5c1a0000000000000000000000000236",
    ask = "h5c1a0000000000000000000000000237",
    done = "h5c1a0000000000000000000000000238",
}
local T = {
    need = "营地补给不足：解除「狂饮暴食」需要 40 点补给。",
    ask = "解除「狂饮暴食」将消耗以下补给，其余退回背包，确认？",
    done = "已消耗补给，「狂饮暴食」已解除。",
    nosack = "献祭容器丢失：无法结算。请重新获得「狂饮暴食」或读档重试。",
    combat = "战斗中无法使用。",
    movefail = "操作失败，已取消：容器与补给都保留，请稍后重试。",
    afterconsume = "补给已扣除，但容器清空失败：容器与剩余物品已保留，请清空容器后再试。",
}

local pending = {}   -- guid -> { text, sack, count, value }
local busy = {}      -- guid -> true（BUSY_MS 内忽略重复点击）
local regrants = 0   -- 本会话已重发容器的次数

-- ---------------------------------------------------------------------------
-- 基础设施（全部 pcall 包裹；Osi.X 取下标本身会抛错，所以一律传闭包）
-- ---------------------------------------------------------------------------
local function log(msg)
    SC.Log("debuff17: " .. tostring(msg))
end

local function save()
    pcall(SC.SaveLog)
end

local function short(guid)
    local u = SC.NormCharId(guid)
    if u then return string.sub(u, 1, 8) end
    return tostring(guid)
end

local function s(v)
    if v == nil then return "nil" end
    local t = tostring(v)
    if t == "" then return "\"\"" end
    return t
end

local function try(fn)
    local ok, res = pcall(fn)
    if ok then return res end
    return nil, tostring(res)
end

local function callT(fn)
    local ok, res = pcall(fn)
    if ok then return true, res end
    return false, tostring(res)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    return ok and tonumber(v) == 1
end

local function stackOf(uuid)
    local v, e = try(function() return Osi.GetStackAmount(uuid) end)
    local n = tonumber(v)
    if n == nil then return nil, e end
    return n
end

-- ---------------------------------------------------------------------------
-- 补给值：statsId 三来源 → Ext.Stats.SupplyValue → 离线表兜底
-- ---------------------------------------------------------------------------
local UUID_TAIL = "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

-- "模板名_<uuid>" -> "模板名"（没有 uuid 尾巴就原样返回）
local function stripUuid(raw)
    if type(raw) ~= "string" or raw == "" then return nil end
    local name = string.match(raw, "^(.-)_(" .. UUID_TAIL .. ")")
    if name and name ~= "" then return name end
    return raw
end

-- 物品 statsId 的三个来源（顺序：GetStatString → GetTemplate 去尾 → Data.StatsId）
local function rawSources(uuid)
    local out = {}
    local statStr, ssErr = try(function() return Osi.GetStatString(uuid) end)
    if type(statStr) == "string" and statStr ~= "" and statStr ~= "nil" then
        out.statstring = statStr
    end
    out.ssErr = ssErr
    local tplRaw = try(function() return Osi.GetTemplate(uuid) end)
    if type(tplRaw) == "string" and tplRaw ~= "" then
        out.template = tplRaw
        out.templateSid = stripUuid(tplRaw)
    end
    local ent = try(function() return Ext.Entity.Get(uuid) end)
    if ent then
        local v = try(function() return ent.Data.StatsId end)
        if v ~= nil and tostring(v) ~= "" then out.data = tostring(v) end
    end
    return out
end

local function candidatesOf(src)
    local out = {}
    if src.statstring then out[#out + 1] = { sid = src.statstring, src = "statstring" } end
    if src.templateSid then out[#out + 1] = { sid = src.templateSid, src = "template" } end
    if src.data then out[#out + 1] = { sid = src.data, src = "data" } end
    return out
end

-- 离线补给表（Shared/Data/SupplyValues.lua，189 条；Ext.Stats 读不到时兜底）
local SUPPLY_TBL = nil
local function supplyTable()
    if SUPPLY_TBL == nil then
        local ok, tbl = pcall(function() return Ext.Require("Shared/Data/SupplyValues.lua") end)
        if ok and type(tbl) == "table" then
            SUPPLY_TBL = tbl
        else
            SUPPLY_TBL = false
            log("supply table unavailable: " .. tostring(tbl))
        end
    end
    if SUPPLY_TBL == false then return nil end
    return SUPPLY_TBL
end

-- 单件补给值：按候选顺序试 Ext.Stats.SupplyValue，取不到再查离线表。
-- 返回 (值, sid, src=stats|table|zero, rawSources)
local function supplyOf(uuid)
    local src = rawSources(uuid)
    local cands = candidatesOf(src)
    local tbl = supplyTable()
    local firstSid = cands[1] and cands[1].sid or nil
    for _, c in ipairs(cands) do
        local sid = c.sid
        if type(sid) == "string" and sid ~= "" then
            local st = try(function() return Ext.Stats.Get(sid) end)
            local v = nil
            if st then v = try(function() return st.SupplyValue end) end
            local n = tonumber(v)
            if n and n > 0 then return math.floor(n), sid, "stats", src end
            local tn = tbl and tonumber(tbl[sid]) or nil
            if tn and tn > 0 then return math.floor(tn), sid, "table", src end
        end
    end
    return 0, firstSid, "zero", src
end

-- 一个 owner（角色或容器）里的所有物品 uuid
local function scanOwner(ownerGuid)
    local out = {}
    local ent = try(function() return Ext.Entity.Get(ownerGuid) end)
    if not ent then return out end
    local invOwner = try(function() return ent.InventoryOwner end)
    if not invOwner then return out end
    local invs = try(function() return invOwner.Inventories end)
    if not invs then return out end
    local n = try(function() return #invs end)
    if not n then return out end
    for i = 1, n do
        local cont = try(function() return invs[i].InventoryContainer end)
        if cont then
            local tabs = try(function() return cont.Items end)
            if tabs then
                for _, slot in pairs(tabs) do
                    local item = try(function() return slot.Item end)
                    if item then
                        local uuid = try(function() return item.Uuid.EntityUuid end)
                        if uuid then out[#out + 1] = tostring(uuid) end
                    end
                end
            end
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- 献祭容器定位
-- ---------------------------------------------------------------------------
local function sackTpl()
    return SC.GLUTTONY_SACK_TPL
end

local function templateMatches(uuid, wantTpl)
    if not wantTpl then return false end
    local want = string.lower(tostring(wantTpl))
    local obj = try(function() return Ext.Template.GetTemplate(uuid) end)
    if obj ~= nil then
        local id = try(function() return obj.Id end)
        if id ~= nil and string.lower(tostring(id)) == want then return true end
    end
    local raw = try(function() return Osi.GetTemplate(uuid) end)
    if type(raw) == "string" then
        local u = string.match(raw, UUID_TAIL)
        if u and string.lower(u) == want then return true end
    end
    return false
end

-- 返回容器 uuid 或 nil。root 的 HasItemTpl 若直接给 uuid 就用它，否则扫角色背包按模板匹配。
local function findSack(guid)
    local tpl = sackTpl()
    if not tpl then return nil, "SC.GLUTTONY_SACK_TPL missing" end

    local has = SC.Debuffs and SC.Debuffs.HasItemTpl
    if type(has) == "function" then
        local ok, v = pcall(has, guid, tpl)
        if ok and type(v) == "string" and #v >= 32 then
            return v
        end
    end

    for _, uuid in ipairs(scanOwner(guid)) do
        if templateMatches(uuid, tpl) then return uuid end
    end
    return nil, "not in " .. short(guid) .. "'s inventory"
end

-- 扫容器：返回 items（每个物品实体 uuid/tpl/unit/count/supply）、
-- supplyItems(补给堆数)、supplyUnits(补给件数)、supplyTotal(补给点数)、容器总件数
local function collectSack(sackUuid)
    local items = {}
    local list = scanOwner(sackUuid)
    local supplyTotal, supplyItems, supplyUnits = 0, 0, 0
    for _, uuid in ipairs(list) do
        local unit, sid = supplyOf(uuid)
        local count = stackOf(uuid) or 1
        local isSupply = (unit or 0) > 0 and count > 0
        items[#items + 1] = {
            uuid = uuid, tpl = sid or "?", unit = unit or 0, count = count, supply = isSupply,
        }
        if isSupply then
            supplyTotal = supplyTotal + unit * count
            supplyItems = supplyItems + 1
            supplyUnits = supplyUnits + count
        end
    end
    return items, supplyItems, supplyUnits, supplyTotal, #list
end

-- 贪心（按整堆）：stackValue = unit*count，按降序取到 ≥need 的「最少堆数」。
-- 返回 picks（选中的堆：uuid/tpl/count/unit/value）、总件数、覆盖点数
local function plan(items, need)
    local stacks = {}
    for _, it in ipairs(items) do
        local unit = it.unit or 0
        local count = it.count or 0
        if unit > 0 and count > 0 then
            stacks[#stacks + 1] = {
                uuid = it.uuid, tpl = it.tpl, count = count, unit = unit,
                value = unit * count,
            }
        end
    end
    table.sort(stacks, function(a, b)
        if a.value ~= b.value then return a.value > b.value end
        return a.count > b.count
    end)
    local picks, left, taken = {}, need, 0
    for _, s in ipairs(stacks) do
        if left <= 0 then break end
        picks[#picks + 1] = s
        left = left - s.value
        taken = taken + s.count
    end
    local covered = need - left
    if covered < 0 then covered = 0 end
    return picks, taken, covered
end

local function alert(guid, handle, fallback, extra)
    local text = nil
    if handle then text = SC.Text(handle, fallback) else text = fallback end
    if type(text) ~= "string" or text == "" then text = fallback or "" end
    if extra then text = text .. tostring(extra) end
    if text == "" then return end
    pcall(Osi.OpenMessageBox, guid, text)
end

-- ---------------------------------------------------------------------------
-- 对外接口
-- ---------------------------------------------------------------------------
function SC.Debuff17.Owns(guid)
    guid = SC.NormCharId(guid)
    if not guid then return false end
    return hasPassive(guid, PASSIVE)
end

-- 兼容保留：root 的 Debuffs.lua 现在自己 AddSpell/AddItemTpl，这里只补动作，不补容器。
function SC.Debuff17.Grant(guid, spell)
    guid = SC.NormCharId(guid)
    if not guid then return end
    spell = spell or SPELL
    local ok, err = callT(function() return Osi.AddSpell(guid, spell, 1, 1) end)
    log("grant(compat) spell=" .. tostring(spell) .. " -> " .. short(guid)
        .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

-- 解除：被动 + 容器(RemoveItemTpl) + 动作 + 标记状态 + state.debuffs.ids
function SC.Debuff17.Cure(guid, why)
    guid = SC.NormCharId(guid)
    if not guid then return end
    local hadPassive = hasPassive(guid, PASSIVE)
    if hadPassive then pcall(Osi.RemovePassive, guid, PASSIVE) end

    local okTpl, tplErr = nil, nil
    local tpl = sackTpl()
    if tpl and SC.Debuffs and type(SC.Debuffs.RemoveItemTpl) == "function" then
        okTpl, tplErr = callT(function() return SC.Debuffs.RemoveItemTpl(guid, tpl) end)
    else
        okTpl, tplErr = false, "RemoveItemTpl unavailable"
    end

    local okR, errR = callT(function() return Osi.RemoveSpell(guid, SPELL, 1) end)
    if not okR then
        callT(function() return Osi.RemoveSpell(guid, SPELL, 1, 1) end)
    end
    pcall(Osi.RemoveStatus, guid, MARK)
    pending[guid] = nil

    local okS = pcall(function()
        local st = SC.State.Load()
        local c = SC.State.Char(st, guid)
        if c and type(c.debuffs) == "table" and type(c.debuffs.ids) == "table" then
            c.debuffs.ids[DEBUFF_ID] = nil
            SC.State.Save(st)
        end
    end)

    log(string.format("cured why=%s passive=%s tpl=%s spell=%s state=%s%s%s",
        tostring(why), tostring(hadPassive), tostring(okTpl), tostring(okR), tostring(okS),
        okR and "" or (" spellErr=" .. tostring(errR)),
        okTpl and "" or (" tplErr=" .. tostring(tplErr))))
    save()
end

-- 容器自检：SC.IsContainer ~= true 一律视为坏（false 和 nil 都算）→ 删旧重发。
-- 返回 true=可用；false=已重发（调用方需等一会儿再找新容器）。正常路径不打日志。
local function sackCheck(guid, sack)
    local isC = SC.IsContainer(sack)
    if isC == true then return true end
    local stale = true
    local items = #scanOwner(sack)
    -- 兜底：坏容器里居然有东西（不该发生）就不动它，避免误删玩家物品
    if items > 0 then
        log("sack check: stale but has items=" .. tostring(items) .. " -> keep (not removing)")
        return true
    end
    if regrants >= MAX_REGRANTS then
        log("sack check: regrant cap reached (" .. tostring(regrants) .. ") -> skip")
        return false
    end
    regrants = regrants + 1
    pcall(Osi.RequestDelete, sack)
    local ok, err = false, "AddItemTpl unavailable"
    local add = SC.Debuffs and SC.Debuffs.AddItemTpl
    if type(add) == "function" and sackTpl() then
        ok, err = callT(function() return add(guid, sackTpl()) end)
    end
    log(string.format("stale sack removed, re-granted uuid=%s isContainer=%s stale=%s count=%d ok=%s%s",
        short(sack), tostring(isC), tostring(stale), regrants, tostring(ok),
        ok and "" or (" err=" .. tostring(err))))
    return false
end

-- 给所有「拥有 #17」的队员自检一次容器（install+8s / LevelGameplayStarted+5s / 点动作 三处触发）
local function healOwners(reason)
    local members, merr = try(function() return SC.PartyMembers() end)
    if type(members) ~= "table" then
        log("heal owners: PartyMembers failed " .. tostring(merr))
        return
    end
    local n, fixed = 0, 0
    for _, guid in ipairs(members) do
        if SC.Debuff17.Owns(guid) then
            n = n + 1
            local sack = findSack(guid)
            if sack then
                if not sackCheck(guid, sack) then fixed = fixed + 1 end
            elseif regrants < MAX_REGRANTS then
                regrants = regrants + 1
                local ok, err = false, "AddItemTpl unavailable"
                local add = SC.Debuffs and SC.Debuffs.AddItemTpl
                if type(add) == "function" and sackTpl() then
                    ok, err = callT(function() return add(guid, sackTpl()) end)
                end
                log(string.format("heal owners: missing sack -> re-grant uuid=%s count=%d ok=%s%s",
                    short(guid), regrants, tostring(ok), ok and "" or (" err=" .. tostring(err))))
                fixed = fixed + 1
            else
                log("heal owners: missing sack but regrant cap reached guid=" .. short(guid))
            end
        end
    end
    -- 只在真的修过时打一条；正常等级切换保持安静
    if fixed > 0 then
        log(string.format("heal owners n=%d fixed=%d reason=%s", n, fixed, tostring(reason)))
    end
    save()
end

local function moveItemRaw(guid, uuid)
    local ok = callT(function() return Osi.ToInventory(uuid, guid, 1, 1, 0) end)
    if not ok then ok = callT(function() return Osi.ToInventory(uuid, guid, 1, 1) end) end
    if not ok then ok = callT(function() return Osi.ToInventory(uuid, guid) end) end
    return ok
end

-- 一次性把容器里所有东西搬到角色背包（主路径）
local function moveAllOut(sack, guid)
    local ok = callT(function() return Osi.MoveAllItemsTo(sack, guid) end)
    if not ok then ok = callT(function() return Osi.MoveAllItemsTo(sack, guid, 1, 1) end) end
    if not ok then ok = callT(function() return Osi.MoveAllItemsTo(sack, guid, 1, 1, 0) end) end
    return ok
end

-- 容器当前内容（用项目现成的读法）；接口不可用返回 nil
local function sackItems(sack)
    if not (SC.Crucible and SC.Crucible.ReadBagItems) then return nil end
    local items = try(function() return SC.Crucible.ReadBagItems({ uuid = sack }) end)
    if type(items) ~= "table" then return nil end
    return items
end

local function sackCount(sack)
    local items = sackItems(sack)
    if not items then return nil end
    return #items
end

-- 取消：容器与物品全部保留，弹提示（绝不回退成整堆销毁）
local function cancelPurge(guid, reason)
    alert(guid, nil, T.movefail)
    log("cancel: " .. tostring(reason) .. " (sack kept, debuff kept)")
    save()
end

-- 选中堆已经删掉之后、容器清空失败：保留容器与 debuff（不删袋、不解除）
local function stopAfterConsume(guid, reason)
    alert(guid, nil, T.afterconsume)
    log("moveall failed after consume (sack kept; debuff kept) reason=" .. tostring(reason))
    save()
end

-- 容器已空 → 删袋 → 解除
local function finishSack(guid, sack, taken, value)
    local ok, err = callT(function() return Osi.RequestDelete(sack) end)
    log("consume sack=" .. short(sack) .. " ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    SC.Debuff17.Cure(guid, "purge")
    alert(guid, H.done, T.done, string.format("（%d 件 / %d 点）", taken, value))
    save()
end

-- 步骤 3：把剩下没选中的（多余补给 + 非补给）一次性搬进角色背包
local function moveRestOut(guid, sack, taken, value)
    local before = sackCount(sack)
    local okMove = moveAllOut(sack, guid)
    Ext.Timer.WaitForRealtime(500, function()
        local left = sackItems(sack)
        local leftN = left and #left or nil
        log(string.format("moveall ok=%s sackBefore=%s sackAfter=%s",
            tostring(okMove), tostring(before), tostring(leftN)))
        if leftN == nil then
            stopAfterConsume(guid, "moveall unverified")
            return
        end
        if leftN > 0 then
            -- 兜底：逐件补搬（5 参优先），再等 400ms 复核
            for _, it in ipairs(left) do
                local ok = moveItemRaw(guid, it.uuid)
                log(string.format("fallback move tpl=%s ok=%s", s(it.tpl), tostring(ok)))
            end
            Ext.Timer.WaitForRealtime(400, function()
                local left2 = sackItems(sack)
                local left2N = left2 and #left2 or nil
                log("moveall recheck sackAfter=" .. tostring(left2N))
                if left2N == nil or left2N > 0 then
                    stopAfterConsume(guid, "moveall failed")
                    return
                end
                finishSack(guid, sack, taken, value)
            end)
            return
        end
        finishSack(guid, sack, taken, value)
    end)
end

-- 步骤 2：先在容器内删除选中的堆（按 uuid 删，不受背包合并影响）
local function deletePicks(guid, sack, picks, taken, value)
    for _, p in ipairs(picks) do
        local ok, err = callT(function() return Osi.RequestDelete(p.uuid) end)
        log(string.format("delete pick tpl=%s count=%d ok=%s%s",
            s(p.tpl), p.count, tostring(ok), ok and "" or (" err=" .. tostring(err))))
    end

    Ext.Timer.WaitForRealtime(400, function()
        local gone = 0
        for _, p in ipairs(picks) do
            local exists = true
            if SC.EntityExists then exists = SC.EntityExists(p.uuid) end
            if not exists then gone = gone + 1 end
        end
        log(string.format("delete verify gone=%d/%d", gone, #picks))
        if gone < #picks then
            cancelPurge(guid, "delete verify failed")
            return
        end
        moveRestOut(guid, sack, taken, value)
    end)
end

-- 真正的结算流程（stale 容器会自愈后重试一次）
local function settle(guid, attempt)
    local sack, why = findSack(guid)
    if not sack then
        alert(guid, nil, T.nosack)
        log("no sack (" .. tostring(why) .. ") guid=" .. short(guid))
        save()
        return
    end

    if not sackCheck(guid, sack) then
        if attempt >= 2 then
            alert(guid, nil, T.nosack)
            log("stale sack persists after re-grant guid=" .. short(guid))
            save()
            return
        end
        Ext.Timer.WaitForRealtime(500, function()
            local ok, err = pcall(settle, guid, attempt + 1)
            if not ok then log("settle retry error " .. tostring(err)) end
        end)
        return
    end

    -- 任务物品标记（橙色边框）：StoryItem 是实例标志，新建/旧实例都要补标一次（幂等）
    if SC.ItemGuard and type(SC.ItemGuard.MarkStory) == "function" then
        pcall(SC.ItemGuard.MarkStory, sack)
    end

    local items, _supplyItems, supplyUnits, supplyTotal = collectSack(sack)

    if supplyTotal < NEED then
        alert(guid, H.need, T.need, string.format("（当前可用 %d 点）", supplyTotal))
        log(string.format("not enough supplyTotal=%d need=%d", supplyTotal, NEED))
        save()
        return
    end

    local picks, taken, value = plan(items, NEED)
    log(string.format("plan stacks picked=%d takenUnits=%d value=%d need=%d",
        #picks, taken, value, NEED))
    -- 口径（用户 2026-12-03 定）：按整堆，只消耗最少堆数组合，其余退回背包
    local text = SC.Text(H.ask, T.ask)
        .. string.format("（将消耗 %d 件 / %d 点，其余退回背包）", taken, value)
    pending[guid] = {
        text = text, sack = sack, count = taken, value = value,
        items = supplyUnits, total = supplyTotal,
    }
    local ok, err = callT(function() return Osi.OpenMessageBoxYesNo(guid, text) end)
    if not ok then
        pending[guid] = nil
        log("ask failed: " .. tostring(err))
    end
    Ext.Timer.WaitForRealtime(PENDING_TTL_MS, function()
        local p = pending[guid]
        if p and p.text == text then
            pending[guid] = nil
            log("ask timed out (no answer in 60s) guid=" .. short(guid))
            save()
        end
    end)
    save()
end

-- ---------------------------------------------------------------------------
-- 点击动作 → 结算 → 确认框
-- ---------------------------------------------------------------------------
local function onStatus(character, status, source, args)
    if type(status) ~= "string" or status ~= MARK then return end
    local guid = SC.NormCharId(character)
    if not guid then return end
    pcall(Osi.RemoveStatus, guid, MARK)

    if not SC.Debuff17.Owns(guid) then
        log("cast ignored (no passive) guid=" .. short(guid))
        return
    end
    if pending[guid] or busy[guid] then
        return
    end
    busy[guid] = true
    Ext.Timer.WaitForRealtime(BUSY_MS, function() busy[guid] = nil end)

    if inCombat(guid) then
        alert(guid, SC.Loca and SC.Loca.notif_combat, T.combat)
        log("refuse inCombat guid=" .. short(guid))
        save()
        return
    end

    settle(guid, 1)
end

-- 确认框回调：MessageBoxYesNoClosed(character, message, result)，result==1 = Yes
local function onYesNo(character, message, result)
    local guid = SC.NormCharId(character)
    if not guid then return end
    local p = pending[guid]
    if not p then return end
    if tostring(message) ~= p.text then
        log("yesno ignored (text mismatch) guid=" .. short(guid))
        return
    end
    pending[guid] = nil

    if tonumber(result) ~= 1 then
        save()
        return
    end
    if not SC.Debuff17.Owns(guid) then
        log("yesno ignored (no longer owner) guid=" .. short(guid))
        return
    end
    local exists = true
    if SC.EntityExists then exists = SC.EntityExists(p.sack) end
    if not exists then
        alert(guid, nil, T.nosack)
        log("yesno: sack gone before confirm (" .. short(p.sack) .. ")")
        save()
        return
    end

    -- 结算期间锁住动作，避免玩家在 500ms 复核窗口内再点一次
    busy[guid] = true
    Ext.Timer.WaitForRealtime(5000, function() busy[guid] = nil end)

    -- 确认框期间玩家可能改过容器内容：重扫并以最新结果为准（picks = 选中的整堆）
    local items, _supplyItems, _supplyUnits, supplyTotal = collectSack(p.sack)
    if supplyTotal < NEED then
        alert(guid, H.need, T.need, string.format("（当前可用 %d 点）", supplyTotal))
        log(string.format("yesno: rescan not enough supplyTotal=%d need=%d (cancelled, nothing destroyed)",
            supplyTotal, NEED))
        save()
        return
    end
    local picks, taken, value = plan(items, NEED)

    -- 顺序（用户 2026-12-03 定）：先把选中堆删掉（在容器内、按 uuid，不受背包合并影响），
    -- 再把剩下的搬出去；搬不完就保留容器与 debuff（选中的那几堆算已消耗）。
    deletePicks(guid, p.sack, picks, taken, value)
    save()
end

-- ---------------------------------------------------------------------------
-- install（幂等；接线由 root 负责，本文件不改 Server/Init.lua）
-- ---------------------------------------------------------------------------
function SC.Debuff17.Install()
    if SC.Debuff17.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff17.installed = true

    local okS, errS = pcall(function()
        Ext.Osiris.RegisterListener("StatusApplied", 4, "after", onStatus)
    end)
    local okM, errM = pcall(function()
        Ext.Osiris.RegisterListener("MessageBoxYesNoClosed", 3, "after", onYesNo)
    end)
    log("install StatusApplied/4=" .. tostring(okS)
        .. " MessageBoxYesNoClosed/3=" .. tostring(okM)
        .. (okS and "" or (" errS=" .. tostring(errS)))
        .. (okM and "" or (" errM=" .. tostring(errM))))
    if not (okS and okM) then SC.Debuff17.installed = false end

    -- 容器自愈的两个定时入口（点动作时还有一次，双保险）
    local okH, errH = pcall(function()
        Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function()
            Ext.Timer.WaitForRealtime(5000, function()
                local ok, err = pcall(healOwners, "level+5s")
                if not ok then log("heal owners error " .. tostring(err)) end
            end)
        end)
    end)
    if not okH then log("install heal hook failed: " .. tostring(errH)) end
    Ext.Timer.WaitForRealtime(8000, function()
        local ok, err = pcall(healOwners, "install+8s")
        if not ok then log("heal owners error " .. tostring(err)) end
    end)

    save()
end

return SC.Debuff17
