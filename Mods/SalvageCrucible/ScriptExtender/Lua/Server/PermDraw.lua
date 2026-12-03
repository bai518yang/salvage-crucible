-- 永久 buff 抽取（设计 §5.4，2026-11-30 重写）。
--
-- 旧实现把「档位池 / 等级 / 元素 / 隐藏变体 / 技能提示 / 命运编织 hook」全塞在
-- Crucible.lua 里，靠 if idx == 5 / 16 打补丁。现在改成：
--   * Perms.lua 是唯一数据源：每项带 kind（levels / variants / elements / aura）、
--     cap、levels、charges、hidden 等；
--   * 本模块只做 OwnedLevel → Pool → Grant → 提示；
--   * 特殊效果用数据字段（fate = true、detail = "skill"）声明，不写设计编号分支。
-- 编号按新 3.2 文档：金 1-3 / 紫 4-10 / 蓝 11-20；旧存档不迁移。
SC = SC or {}
SC.PermDraw = SC.PermDraw or {}

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function addPassive(guid, id)
    if not id or hasPassive(guid, id) then return false end
    return pcall(Osi.AddPassive, guid, id)
end

local function removePassive(guid, id)
    if id then pcall(Osi.RemovePassive, guid, id) end
end

local function levelId(design, n)
    local lv = design.levels and design.levels[n]
    return lv and lv.id or nil
end

-- 已拥有等级：elements 型看"有没有任意一条元素被动"；其余看等级被动
function SC.PermDraw.OwnedLevel(guid, design)
    if design.kind == "elements" then
        for _, e in ipairs(design.elements or {}) do
            if hasPassive(guid, e.id) then return 1 end
        end
        return 0
    end
    local lv = 0
    for n = 1, #(design.levels or {}) do
        if hasPassive(guid, design.levels[n].id) then lv = n end
    end
    return lv
end

-- 设计名句柄：elements/aura 型可能没有等级名，用设计级 name
local function nameHandle(design, lv)
    local level = design.levels and design.levels[lv]
    return (level and level.name) or design.name
end

local function grantLevels(guid, design, n)
    local level = design.levels and design.levels[n]
    local prev = design.levels and design.levels[n - 1]
    if n > 1 then
        removePassive(guid, levelId(design, n - 1))
        if prev and prev.extra then removePassive(guid, prev.extra) end
    end
    addPassive(guid, levelId(design, n))
    if level and level.extra then addPassive(guid, level.extra) end
    -- 充能被动（猎人直觉 / 命运编织）：换级时一并换掉
    if design.charges and #design.charges > 0 then
        if n > 1 then removePassive(guid, design.charges[n - 1].id) end
        addPassive(guid, design.charges[n].id)
    end
end

local function grantVariant(guid, design, n)
    grantLevels(guid, design, n)
    local pool = {}
    for _, h in ipairs(design.hidden or {}) do
        if not hasPassive(guid, h.id) then pool[#pool + 1] = h end
    end
    if #pool == 0 then
        SC.Log("perm: no variant left for design " .. tostring(design.idx))
        return nil
    end
    local pick = pool[math.random(#pool)]
    addPassive(guid, pick.id)
    SC.Log("perm: variant " .. tostring(pick.id) .. " for design " .. tostring(design.idx))
    if design.detail == "skill" then
        return (pick.cn or tostring(pick.skill)) .. "（+2）"
    end
    return nil
end

local function grantElement(guid, design)
    local pool = {}
    for _, e in ipairs(design.elements or {}) do
        if not hasPassive(guid, e.id) then pool[#pool + 1] = e end
    end
    if #pool == 0 then return nil end
    local pick = pool[math.random(#pool)]
    addPassive(guid, pick.id)
    SC.Log("perm: element " .. tostring(pick.element) .. " for design " .. tostring(design.idx))
    return nil
end

-- 返回 detail：本次额外获得的具体内容（如随机技能名），用于合并成一条提示
function SC.PermDraw.Grant(guid, design, n)
    local kind = design.kind
    local detail
    if kind == "elements" then
        detail = grantElement(guid, design)
    elseif kind == "variants" then
        detail = grantVariant(guid, design, n)
    else
        grantLevels(guid, design, n)
    end
    if design.fate then pcall(SC.Fate.OnGranted, guid) end
    return detail
end

function SC.PermDraw.Pool(guid, tier)
    local out = {}
    for _, design in ipairs((SC.Perms or {})[tier] or {}) do
        if SC.PermDraw.OwnedLevel(guid, design) < design.cap then
            out[#out + 1] = design
        end
    end
    return out
end

local function notify(guid, design, lv, detail)
    SC.Alert(guid, SC.Loca.notif_essence,
        SC.Text(nameHandle(design, lv)) .. (detail and ("：" .. detail) or ""))
end

function SC.PermDraw.OnEssenceUsed(characterGuid, tier)
    local guid = SC.NormCharId(characterGuid)
    if not guid then return end
    local list = (SC.Perms or {})[tier] or (SC.Perms or {}).blue or {}

    local pool = SC.PermDraw.Pool(guid, tier)
    if #pool == 0 then
        SC.Log("essence used: tier=" .. tostring(tier) .. " pool exhausted")
        SC.Alert(guid, SC.Loca.notif_full)
        SC.SaveLog()
        return
    end
    local design = pool[math.random(#pool)]
    local lv = SC.PermDraw.OwnedLevel(guid, design) + 1
    local detail = SC.PermDraw.Grant(guid, design, lv)
    SC.Log("essence used: tier=" .. tostring(tier) .. " design=" .. tostring(design.idx)
        .. " level=" .. tostring(lv) .. "/" .. tostring(design.cap))
    notify(guid, design, lv, detail)

    pcall(SC.Aura.Invalidate, guid)
    SC.SaveLog()
end

return SC.PermDraw
