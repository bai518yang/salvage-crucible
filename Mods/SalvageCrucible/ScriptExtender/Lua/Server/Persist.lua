-- SalvageCrucible P1d persistence: 用「隐藏状态」当存档变量。
--
-- 为什么改：BG3SE 的 ModVars 在本环境不可用（P1b/P1c 两轮实测都在
-- Ext.Vars.GetModVariables 处报错，导致整套持久化静默失效：读档后
-- 献祭次数被重置）。而**状态（status）是实测可行的**——上一轮 debuff
-- 读档后仍然保留，证明状态会存进存档。
--
-- 所以把「每长休次数 / 待领奖励档位 / 怨念层数 / 行囊已初始化」全部
-- 编码成隐藏状态（SCR_P_*），全部 DisablePortraitIndicator，玩家看不到。
-- 每次读档由 SC.State 从状态反推，写入时同步改状态。
SC = SC or {}
SC.Persist = SC.Persist or {}

SC.Persist.IDS = {
    -- 二进制位编码：bit1,2,4,8,16,32,64 -> 可表示 0..127
    USED = {
        "SCR_P_USED1", "SCR_P_USED2", "SCR_P_USED3", "SCR_P_USED4",
        "SCR_P_USED5", "SCR_P_USED6", "SCR_P_USED7",
    },
    TIER = {
        "SCR_P_TIER0", "SCR_P_TIER1", "SCR_P_TIER2",
        "SCR_P_TIER3", "SCR_P_TIER4", "SCR_P_TIER5",
    },
    GRUDGE = { "SCR_P_GRUDGE1", "SCR_P_GRUDGE2", "SCR_P_GRUDGE3" },
    BAG = "SCR_P_BAG",
    TALIS = "SCR_P_TALIS",
    WARD = "SCR_P_WARD",
}

SC.Persist.readApi = nil

-- 读：先试 HasActiveStatus，失败再试 HasAppliedStatus
function SC.Persist.Has(guid, id)
    if not guid or not id then return false end
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and v ~= nil then
        SC.Persist.readApi = "HasActiveStatus"
        return tonumber(v) == 1
    end
    local ok2, v2 = pcall(Osi.HasAppliedStatus, guid, id)
    if ok2 and v2 ~= nil then
        SC.Persist.readApi = "HasAppliedStatus"
        return tonumber(v2) == 1
    end
    return false
end

local function apply(guid, id)
    local ok, err = pcall(Osi.ApplyStatus, guid, id, -1)
    if not ok then SC.Log("persist: ApplyStatus failed " .. tostring(id) .. " " .. tostring(err)) end
    return ok
end

local function remove(guid, id)
    pcall(Osi.RemoveStatus, guid, id)
end

function SC.Persist.SetUsed(guid, n)
    n = math.max(0, math.min(127, tonumber(n) or 0))
    local bit = 1
    for i = 1, #SC.Persist.IDS.USED do
        if math.floor(n / bit) % 2 == 1 then apply(guid, SC.Persist.IDS.USED[i])
        else remove(guid, SC.Persist.IDS.USED[i]) end
        bit = bit * 2
    end
end

function SC.Persist.SetTier(guid, tier)
    local ids = SC.Persist.IDS.TIER
    local want = tonumber(tier)
    for i = 1, #ids do
        if want ~= nil and (i - 1) == want then apply(guid, ids[i])
        else remove(guid, ids[i]) end
    end
end

-- 死亡抗拒：当天是否已用掉"倒地 1 HP 站起"
function SC.Persist.WardUsed(guid)
    return SC.Persist.Has(guid, SC.Persist.IDS.WARD)
end

function SC.Persist.SetWardUsed(guid, used)
    if used then apply(guid, SC.Persist.IDS.WARD)
    else remove(guid, SC.Persist.IDS.WARD) end
end

-- 转运护符：当天是否已用掉"大失败归零"
function SC.Persist.TalismanUsed(guid)
    return SC.Persist.Has(guid, SC.Persist.IDS.TALIS)
end

function SC.Persist.SetTalismanUsed(guid, used)
    if used then apply(guid, SC.Persist.IDS.TALIS)
    else remove(guid, SC.Persist.IDS.TALIS) end
end

function SC.Persist.SetGrudge(guid, n)
    n = math.max(0, math.min(3, tonumber(n) or 0))
    for i = 1, #SC.Persist.IDS.GRUDGE do
        if i <= n then apply(guid, SC.Persist.IDS.GRUDGE[i])
        else remove(guid, SC.Persist.IDS.GRUDGE[i]) end
    end
end

function SC.Persist.MarkBag(guid)
    apply(guid, SC.Persist.IDS.BAG)
end

function SC.Persist.BagMarked(guid)
    return SC.Persist.Has(guid, SC.Persist.IDS.BAG)
end

-- 从状态反推一个角色的持久数据
function SC.Persist.Read(guid)
    local out = { used = 0, tier = nil, grudge = 0, bagDone = false }
    if not guid then return out end
    local bit = 1
    for i, id in ipairs(SC.Persist.IDS.USED) do
        if SC.Persist.Has(guid, id) then out.used = out.used + bit end
        bit = bit * 2
    end
    for i, id in ipairs(SC.Persist.IDS.TIER) do
        if SC.Persist.Has(guid, id) then out.tier = i - 1 end
    end
    for i, id in ipairs(SC.Persist.IDS.GRUDGE) do
        if SC.Persist.Has(guid, id) then out.grudge = i end
    end
    out.bagDone = SC.Persist.Has(guid, SC.Persist.IDS.BAG)
    return out
end

-- 当日已获得的 debuff 数量（普通 debuff 状态数 + 怨念层数）
function SC.Persist.ReadDebuffCount(guid)
    if not guid or type(SC.DEBUFFS) ~= "table" then return 0 end
    local n = 0
    for _, d in ipairs(SC.DEBUFFS) do
        if d.id ~= SC.GRUDGE_STATUS then
            if SC.Debuffs and SC.Debuffs.Owns then
                if SC.Debuffs.Owns(guid, d) then n = n + 1 end
            elseif SC.Persist.Has(guid, d.id) then
                n = n + 1
            end
        end
    end
    n = n + (tonumber(SC.Persist.Read(guid).grudge) or 0)
    return n
end

-- 状态快照（给人看，不参与逻辑）
function SC.SaveDumpState(state, reason)
    if type(state) ~= "table" then return end
    local okJ, sig = pcall(Ext.Json.Stringify, state)
    local sigKey = tostring(okJ and sig or "") .. "|" .. tostring(reason)
    if sigKey == (SC.Persist.lastDump or "") then return end
    SC.Persist.lastDump = sigKey
    local lines = {
        "SalvageCrucible state dump  build=" .. tostring(SC.BUILD)
            .. "  reason=" .. tostring(reason),
        "persistence=status(v" .. tostring(SC.Persist.readApi) .. ")",
    }
    local keys = {}
    for k in pairs(state.chars or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local c = state.chars[k]
        local line = string.format("char %s used=%s tier=%s grudge=%s bag=%s",
            k, tostring(c.used), tostring(c.tier), tostring(c.grudge), tostring(c.bag))
        if c.rewards then
            line = line .. " rewards{tier=" .. tostring(c.rewards.tier)
                .. " skills=" .. table.concat(c.rewards.skills or {}, ",") .. "}"
        else
            line = line .. " rewards=nil"
        end
        if type(c.debuffs) == "table" then
            line = line .. " debuffs=" .. tostring(c.debuffs.count or 0)
        end
        lines[#lines + 1] = line
    end
    if #lines <= 2 then
        lines[#lines + 1] = "(no characters tracked yet)"
    end
    pcall(Ext.IO.SaveFile, "SalvageCrucible/p1_state.txt", table.concat(lines, "\n"))
end

function SC.Persist.Save(state)
    SC.SaveDumpState(state, "save")
    return true
end

return SC.Persist
