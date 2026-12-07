-- SalvageCrucible P1b shared init: constants, logging, small helpers.
-- 设计依据：设计终稿 v3.2（冻结）；实现细节见 refs/salvage_crucible_impl_design_v0.1.md §12。
SC = SC or {}

SC.MOD_UUID = "c7f1e2a4-8b3d-4f6a-9d2e-5a4b3c2d1e0f"
SC.MOD_TABLE = "SalvageCrucible"
SC.BUILD = "P2a-1.0.31"

SC.LOG_LINES = {}
SC.LOG_MAX = 400

SC.Consts = Ext.Require("Shared/Data/Consts.lua")
SC.Pools = Ext.Require("Shared/Data/Pools.lua")
SC.Values = Ext.Require("Shared/Data/Values.lua")
SC.TempBuffs = Ext.Require("Shared/Data/TempBuffs.lua")
SC.Perms = Ext.Require("Shared/Data/Perms.lua")
SC.Loca = Ext.Require("Shared/Loca.lua")

-- root templates (Public/SalvageCrucible/RootTemplates/<uuid>.lsf) -------------
SC.BAG_TPL = "5c100001-0000-4000-8000-000000000001"
SC.LIQ_TPL = "5c100002-0000-4000-8000-000000000002"
SC.CONC_TPL = {
    gold = "5c100003-0000-4000-8000-000000000003",
    purple = "5c100004-0000-4000-8000-000000000004",
    blue = "5c100005-0000-4000-8000-000000000005",
}
SC.CONC_SET = {
    [SC.CONC_TPL.gold] = "gold",
    [SC.CONC_TPL.purple] = "purple",
    [SC.CONC_TPL.blue] = "blue",
}
-- #17 献祭容器（只接受营地补给：RootTemplate 带 ContainerContentFilterCondition "IsSupply()"）
SC.GLUTTONY_SACK_TPL = "5c100006-0000-4000-8000-000000000006"
-- vanilla bag: fallback template + bag identification for old saves
SC.VANILLA_BAG_TPL = "3e6aac21-333b-4812-a554-376c2d157ba9"
-- 行囊模板代次：3 = 以 CONT_Bag_A 为父的普通容器（P1c）。
-- 旧存档里的行囊实体是用旧模板（炼金口袋）生成的，模板定义改了也不会自动
-- 补上容器组件，所以 setup 时按这个代次做一次性替换。
SC.BAG_VER = 3

-- spells ---------------------------------------------------------------------
SC.SKILL = {
    SACRIFICE = "SCR_Spell_Sacrifice",
    material = "SCR_Spell_RwMat",
    consumable = "SCR_Spell_RwCons",
    liquid = "SCR_Spell_RwLiq",
    gold = "SCR_Spell_RwGold",
    purple = "SCR_Spell_RwPurple",
    blue = "SCR_Spell_RwBlue",
}

SC.REWARD_SKILLS = {
    SC.SKILL.material, SC.SKILL.consumable, SC.SKILL.liquid,
    SC.SKILL.gold, SC.SKILL.purple, SC.SKILL.blue,
}

-- marker status -> reward kind
SC.REWARD_MARKERS = {
    SCR_MARK_RW_MAT = { kind = "material" },
    SCR_MARK_RW_CONS = { kind = "consumable" },
    SCR_MARK_RW_LIQ = { kind = "liquid" },
    SCR_MARK_RW_GOLD = { kind = "permanent", tier = "gold" },
    SCR_MARK_RW_PURPLE = { kind = "permanent", tier = "purple" },
    SCR_MARK_RW_BLUE = { kind = "permanent", tier = "blue" },
}

SC.SKILL_KIND = {
    [SC.SKILL.material] = { kind = "material" },
    [SC.SKILL.consumable] = { kind = "consumable" },
    [SC.SKILL.liquid] = { kind = "liquid" },
    [SC.SKILL.gold] = { kind = "permanent", tier = "gold" },
    [SC.SKILL.purple] = { kind = "permanent", tier = "purple" },
    [SC.SKILL.blue] = { kind = "permanent", tier = "blue" },
}

-- kind -> reward skill
SC.KIND_SKILL = {
    material = SC.SKILL.material,
    consumable = SC.SKILL.consumable,
    liquid = SC.SKILL.liquid,
    ["permanent_gold"] = SC.SKILL.gold,
    ["permanent_purple"] = SC.SKILL.purple,
    ["permanent_blue"] = SC.SKILL.blue,
}

-- markers applied by reward skills / items (all are silent statuses)
SC.MARKER = {
    SACRIFICE = "SCR_MARK_SACRIFICE",
    LIQUID = "SCR_MARK_LIQUID",
    CONC_GOLD = "SCR_MARK_CONC_GOLD",
    CONC_PURPLE = "SCR_MARK_CONC_PURPLE",
    CONC_BLUE = "SCR_MARK_CONC_BLUE",
}

-- 按设计编号查条目（跨档位；档位以 Perms.lua 的数据为准）
function SC.DesignByIdx(idx)
    for _, tier in ipairs({ "gold", "purple", "blue" }) do
        for _, d in ipairs((SC.Perms or {})[tier] or {}) do
            if d.idx == idx then return d end
        end
    end
    return nil
end

function SC.UsesPerRest()
    return SC.Consts.DRAW.USES_PER_REST
end

-- 20 条熔炉 debuff（编号 / 名称同设计 v3.2 §6.4）。
-- P1c 只接通「抽取 → 施加 → 每日上限 → 长休清除」；具体效果 P3 实装，
-- 现在这些状态只有占位 Boosts(Armour(0))，图标/描述后续替换。
SC.GRUDGE_STATUS = "SCR_DB_20"
SC.DEBUFFS = {
    { id = "SCR_DB_01", name = SC.Loca.debuff_01, combat = true, elements = {
        { element = "Acid",      passive = "SCR_PB_DB_01_ACID",      status = "SCR_DB_01_C_ACID" },
        { element = "Cold",      passive = "SCR_PB_DB_01_COLD",      status = "SCR_DB_01_C_COLD" },
        { element = "Fire",      passive = "SCR_PB_DB_01_FIRE",      status = "SCR_DB_01_C_FIRE" },
        { element = "Force",     passive = "SCR_PB_DB_01_FORCE",     status = "SCR_DB_01_C_FORCE" },
        { element = "Lightning", passive = "SCR_PB_DB_01_LIGHTNING", status = "SCR_DB_01_C_LIGHTNING" },
        { element = "Necrotic",  passive = "SCR_PB_DB_01_NECROTIC",  status = "SCR_DB_01_C_NECROTIC" },
        { element = "Poison",    passive = "SCR_PB_DB_01_POISON",    status = "SCR_DB_01_C_POISON" },
        { element = "Psychic",   passive = "SCR_PB_DB_01_PSYCHIC",   status = "SCR_DB_01_C_PSYCHIC" },
        { element = "Radiant",   passive = "SCR_PB_DB_01_RADIANT",   status = "SCR_DB_01_C_RADIANT" },
        { element = "Thunder",   passive = "SCR_PB_DB_01_THUNDER",   status = "SCR_DB_01_C_THUNDER" },
    } },
    { id = "SCR_DB_02", name = SC.Loca.debuff_02, combat = true, passive = "SCR_PB_DB_02" },
    { id = "SCR_DB_03", name = SC.Loca.debuff_03, combat = true, passive = "SCR_PB_DB_03" },
    { id = "SCR_DB_04", name = SC.Loca.debuff_04, combat = true, passive = "SCR_PB_DB_04" },
    { id = "SCR_DB_05", name = SC.Loca.debuff_05, combat = true, passive = "SCR_PB_DB_05" },
    { id = "SCR_DB_06", name = SC.Loca.debuff_06, combat = true, elements = {
        { element = "Acid",      passive = "SCR_PB_DB_06_ACID",      status = "SCR_DB_06_C_ACID" },
        { element = "Cold",      passive = "SCR_PB_DB_06_COLD",      status = "SCR_DB_06_C_COLD" },
        { element = "Fire",      passive = "SCR_PB_DB_06_FIRE",      status = "SCR_DB_06_C_FIRE" },
        { element = "Force",     passive = "SCR_PB_DB_06_FORCE",     status = "SCR_DB_06_C_FORCE" },
        { element = "Lightning", passive = "SCR_PB_DB_06_LIGHTNING", status = "SCR_DB_06_C_LIGHTNING" },
        { element = "Necrotic",  passive = "SCR_PB_DB_06_NECROTIC",  status = "SCR_DB_06_C_NECROTIC" },
        { element = "Poison",    passive = "SCR_PB_DB_06_POISON",    status = "SCR_DB_06_C_POISON" },
        { element = "Psychic",   passive = "SCR_PB_DB_06_PSYCHIC",   status = "SCR_DB_06_C_PSYCHIC" },
        { element = "Radiant",   passive = "SCR_PB_DB_06_RADIANT",   status = "SCR_DB_06_C_RADIANT" },
        { element = "Thunder",   passive = "SCR_PB_DB_06_THUNDER",   status = "SCR_DB_06_C_THUNDER" },
    } },
    { id = "SCR_DB_07", name = SC.Loca.debuff_07, combat = true, passive = "SCR_PB_DB_07" },
    { id = "SCR_DB_08", name = SC.Loca.debuff_08, combat = true, passive = "SCR_PB_DB_08" },
    { id = "SCR_DB_09", name = SC.Loca.debuff_09, combat = true, passive = "SCR_PB_DB_09" },
    { id = "SCR_DB_10", name = SC.Loca.debuff_10, combat = true, passive = "SCR_PB_DB_10" },
    { id = "SCR_DB_11", name = SC.Loca.debuff_11, combat = true, passive = "SCR_PB_DB_11" },
    { id = "SCR_DB_12", name = SC.Loca.debuff_12, combat = false },
    { id = "SCR_DB_13", name = SC.Loca.debuff_13, combat = false, passive = "SCR_PB_DB_13" },
    { id = "SCR_DB_14", name = SC.Loca.debuff_14, combat = false, passive = "SCR_PB_DB_14" },
    { id = "SCR_DB_15", name = SC.Loca.debuff_15, combat = false, passive = "SCR_PB_DB_15" },
    { id = "SCR_DB_16", name = SC.Loca.debuff_16, combat = false, passive = "SCR_PB_DB_16" },
    { id = "SCR_DB_17", name = SC.Loca.debuff_17, combat = false,
      passive = "SCR_PB_DB_17", spell = "Shout_SCR_DB17_Purge",
      item = SC.GLUTTONY_SACK_TPL },
    { id = "SCR_DB_18", name = SC.Loca.debuff_18, combat = false,
      passive = "SCR_PB_DB_18", aux = { "SCR_DB_18_ISO", "SCR_DB_18_HIT" } },
    { id = "SCR_DB_19", name = SC.Loca.debuff_19, combat = false,
      passive = "SCR_PB_DB_19" },
    { id = "SCR_DB_20", name = SC.Loca.debuff_20, combat = false },
}

-- logging --------------------------------------------------------------------
function SC.Str(v)
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" then
        return tostring(v)
    end
    return "<" .. t .. ">"
end

function SC.Log(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[#parts + 1] = SC.Str(select(i, ...))
    end
    local line = table.concat(parts, " ")
    SC.LOG_LINES[#SC.LOG_LINES + 1] = line
    if #SC.LOG_LINES > SC.LOG_MAX then
        table.remove(SC.LOG_LINES, 1)
    end
    pcall(Ext.Utils.Print, "[SalvageCrucible] " .. line)
end

function SC.Safe(fn, ...)
    local ok, res = pcall(fn, ...)
    if not ok then
        SC.Log("ERROR:", tostring(res))
        return nil
    end
    return res
end

-- 日志落盘：内容没变就不重写（挂机时不再每分钟重写 4-10 次文件）。
-- 仍然写的是完整 400 行，读日志的方式不变。
-- 每 5 分钟强制落盘一次（防止文件被外部删除 / 某次写盘失败后一直不写）。
SC.LOG_FORCE = false
SC.LOG_LAST = nil

function SC.SaveLog()
    local text = table.concat(SC.LOG_LINES, "\n")
    if not SC.LOG_FORCE and text == SC.LOG_LAST then return end
    local ok = pcall(Ext.IO.SaveFile, "SalvageCrucible/p1_log.txt", text)
    if ok then
        SC.LOG_LAST = text
        SC.LOG_FORCE = false
    end
end

function SC.ArmLogForce(intervalMs)
    local ms = tonumber(intervalMs) or 300000
    Ext.Timer.WaitFor(ms, function()
        SC.LOG_FORCE = true
        pcall(SC.SaveLog)
        pcall(SC.ArmLogForce, ms)
    end)
end

-- character ids --------------------------------------------------------------
-- Osiris passes "<name>_<uuid>" (eg. "Elves_Female_High_Player_<uuid>"), while
-- Ext/UI/Host calls pass a bare uuid. Always normalize to the lower-case uuid
-- so that state, spells and bag bookkeeping agree on ONE key per character.
function SC.NormCharId(s)
    if type(s) ~= "string" then return nil end
    local uuid = string.match(s,
        "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$")
    if uuid then return string.lower(uuid) end
    return nil
end

function SC.Host()
    return SC.NormCharId(SC.Safe(Osi.GetHostCharacter))
end

-- 队伍成员（含营地看家，不含召唤物）。枚举失败时回退为主控本人。
function SC.PartyMembers()
    local out, seen = {}, {}
    local function add(u)
        u = SC.NormCharId(u)
        if u and not seen[u] then
            seen[u] = true
            out[#out + 1] = u
        end
    end
    local okE, ents = pcall(function()
        return Ext.Entity.GetAllEntitiesWithComponent("Player")
    end)
    if okE and ents then
        for _, e in pairs(ents) do
            local okU, u = pcall(function() return e.Uuid.EntityUuid end)
            if okU and u then
                local okP, isP = pcall(Osi.IsPartyMember, u)
                if (not okP) or tonumber(isP) == 1 then add(u) end
            end
        end
    end
    if #out == 0 then add(SC.Safe(Osi.GetHostCharacter)) end
    return out
end

-- localization ---------------------------------------------------------------
function SC.Text(handle, fallback)
    if type(handle) ~= "string" then return fallback or "" end
    local ok, s = pcall(Ext.Loca.GetTranslatedString, handle, nil)
    if ok and type(s) == "string" and s ~= "" then return s end
    return fallback or handle
end

-- Osi.ShowNotification takes plain text (not a loca handle): translate first.
-- 需要玩家看清的提示：用消息框（通知条一闪就没）
function SC.Alert(guid, handle, extra)
    if not guid then return end
    local text = SC.Text(handle, nil)
    if type(text) ~= "string" or text == "" then return end
    if type(extra) == "string" then text = text .. extra end
    local ok = pcall(Osi.OpenMessageBox, guid, text)
    if not ok then SC.Notify(guid, handle) end
end

function SC.Notify(guid, handle)
    if not guid then return end
    local text = SC.Text(handle, nil)
    if type(text) ~= "string" or text == "" then return end
    pcall(Osi.ShowNotification, guid, text)
end

-- rng ------------------------------------------------------------------------
function SC.Rand(max)
    if max < 1 then return 1 end
    return math.random(max)
end

function SC.TierFor(B)
    local edges = SC.Consts.TIER_EDGES
    for i = 1, #edges do
        if B < edges[i] then return i - 1 end
    end
    return #edges - 1
end

function SC.QForTier(tier)
    return SC.Consts.TIER_Q[tier + 1] or 1.0
end

function SC.CategoryRoll(tier)
    local C = SC.Consts
    local q = SC.QForTier(tier)
    local order = { "material", "consumable", "temp", "permanent" }
    local weights, total = {}, 0
    for i, cat in ipairs(order) do
        local w = (1 - q) * (C.P0[cat] or 0) + q * (C.P1[cat] or 0)
        weights[i] = w
        total = total + w
    end
    local r = math.random() * total
    local acc = 0
    for i, cat in ipairs(order) do
        acc = acc + weights[i]
        if r <= acc then return cat end
    end
    return order[#order]
end

function SC.PermTierRoll()
    local r = math.random(100)
    local p = SC.Consts.PERM_TIER_P
    if r <= p.gold then return "gold" end
    if r <= p.gold + p.purple then return "purple" end
    return "blue"
end

function SC.RarityRoll()
    local r = math.random(100)
    local p = SC.Consts.RARITY_P
    if r <= p.Common then return "Common" end
    if r <= p.Common + p.Uncommon then return "Uncommon" end
    if r <= p.Common + p.Uncommon + p.Rare then return "Rare" end
    return "VeryRare"
end

-- items ----------------------------------------------------------------------
-- CreateAt (never TemplateAddTo, that double-creates), then move into inventory.
function SC.CreateItemAtInventory(tpl, character)
    local creators = {
        { name = "CreateAt7", args = { tpl, 0, 0, 0, 0, 0, "" } },
        { name = "CreateAt6", args = { tpl, 0, 0, 0, 0, 0 } },
        { name = "CreateAt5", args = { tpl, 0, 0, 0, 0 } },
        { name = "CreateAt4", args = { tpl, 0, 0, 0 } },
    }
    for _, c in ipairs(creators) do
        local ok, res = pcall(Osi.CreateAt, table.unpack(c.args))
        if ok and res ~= nil then
            local okInv = pcall(Osi.ToInventory, res, character, 1, 1, 0)
            if not okInv then okInv = pcall(Osi.ToInventory, res, character, 1, 1) end
            if not okInv then okInv = pcall(Osi.ToInventory, res, character) end
            SC.Log("CreateItem: " .. c.name .. " -> " .. tostring(res)
                .. " toInventory=" .. tostring(okInv))
            return res
        end
    end
    SC.Log("CreateItem: all CreateAt variants failed for " .. tostring(tpl))
    return nil
end

function SC.GetItemNameHandle(itemEntity)
    local ok, handle = pcall(function()
        return itemEntity.DisplayName.NameKey.Handle.Handle
    end)
    if ok and type(handle) == "string" then return handle end
    return nil
end

-- RootTemplate uuid of an existing item entity (nil when unavailable).
-- 实测（P1b 游戏日志）：Osi.GetTemplate 返回 "<模板名>_<uuid>"，例如
-- "cont_gen_alchemypouch_b7543ff4-5010-4c01-9bcd-4da1047aebfc"，
-- 所以必须截出结尾的 uuid，否则模板比对 / 价值表查询永远不命中。
SC.UUID_TAIL = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

function SC.TplOf(itemGuid)
    local ok, t = pcall(Osi.GetTemplate, itemGuid)
    if ok and type(t) == "string" and t ~= "" then
        local u = string.match(t, SC.UUID_TAIL)
        return string.lower(u or t)
    end
    local ok2, obj = pcall(Ext.Template.GetTemplate, itemGuid)
    if ok2 and obj then
        local okId, id = pcall(function() return obj.Id end)
        if okId and type(id) == "string" then return string.lower(id) end
    end
    return nil
end

function SC.EntityExists(guid)
    if not guid then return false end
    local ok, ent = pcall(Ext.Entity.Get, guid)
    return ok and ent ~= nil
end

-- Osi.IsContainer -> true / false / nil(接口不可用，视为未知)
function SC.IsContainer(guid)
    if not guid then return nil end
    local ok, v = pcall(Osi.IsContainer, guid)
    if not ok then return nil end
    local n = tonumber(v)
    if n == nil then return nil end
    return n == 1
end

-- 金币堆叠：整堆按 1 件计（设计：金币按面值计入价值，但占地只算一格）
function SC.IsGoldStack(itemGuid, handle)
    local ok, raw = pcall(Osi.GetTemplate, itemGuid)
    if ok and type(raw) == "string" then
        local s = string.lower(raw)
        if string.find(s, "gold", 1, true) then return true, raw end
    end
    if handle then
        local name = string.lower(SC.Text(handle, ""))
        if string.find(name, "gold", 1, true) or string.find(name, "金币", 1, true) then
            return true, name
        end
    end
    return false
end

function SC.StackAmount(itemGuid)
    local ok, v = pcall(Osi.GetStackAmount, itemGuid)
    local n = ok and tonumber(v) or nil
    if not n or n < 1 then n = 1 end
    return n
end

function SC.ItemGoldValue(itemGuid)
    local ok, v = pcall(Osi.ItemGetGoldValue, itemGuid)
    if ok then
        local n = tonumber(v)
        if n then return n end
    end
    return nil
end

-- 官方 GoldValues 离线表 × 堆叠数量；表缺失时退回运行时 ItemGetGoldValue。
function SC.ItemBaseValue(itemGuid)
    local tpl = SC.TplOf(itemGuid)
    local amount = SC.StackAmount(itemGuid)
    local unit = tpl and SC.Values[tpl] or nil
    local runtime = SC.ItemGoldValue(itemGuid)
    local value, src
    if unit then
        value = unit * amount
        src = "table"
    elseif runtime then
        value = runtime
        src = "runtime"
    else
        value = 0
        src = "none"
    end
    return value, { tpl = tpl, amount = amount, unit = unit, runtime = runtime, src = src }
end

return SC
