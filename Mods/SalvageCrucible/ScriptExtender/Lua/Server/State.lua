-- SalvageCrucible P1d state accessors.
-- 内存表只做本会话缓存；真正跨存档的数据由 Persist.lua（隐藏状态）承载。
SC = SC or {}
SC.State = SC.State or {}
SC.State.MEM = SC.State.MEM or {}

local function blankChar()
    return { used = 0, grudge = 0, gen = 0, bag = nil, rewards = nil,
             debuffs = { count = 0, ids = {} } }
end

function SC.State.Load()
    local st = SC.State.MEM.state
    if type(st) == "table" then return st end
    st = { v = 3, chars = {} }
    SC.State.MEM.state = st
    return st
end

-- 首次接触某角色时，从隐藏状态反推 used/tier/grudge/debuff 数
local function hydrate(c, id)
    local p = SC.Persist.Read(id)
    c.used = p.used
    c.grudge = p.grudge
    c.tier = p.tier
    if type(c.debuffs) ~= "table" then c.debuffs = { count = 0, ids = {} } end
    c.debuffs.ids = {}
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id ~= SC.GRUDGE_STATUS and SC.Debuffs and SC.Debuffs.Owns
            and SC.Debuffs.Owns(id, d) then
            c.debuffs.ids[d.id] = true
        end
    end
    c.debuffs.count = SC.Persist.ReadDebuffCount(id)
    if p.tier ~= nil and type(c.rewards) ~= "table" then
        -- 上次转换发了技能但没用：技能本身还在角色身上，这里只需恢复档位
        c.rewards = { tier = p.tier, skills = {}, results = {} }
    end
    c.loaded = true
    SC.Log(string.format("persist: hydrate used=%d tier=%s grudge=%d debuffs=%d",
        c.used, tostring(c.tier), c.grudge, c.debuffs.count))
end

function SC.State.Char(state, guid)
    if type(state) ~= "table" then return nil end
    local id = SC.NormCharId(guid)
    if not id and type(guid) == "string" then
        id = string.lower(guid)
    end
    if not id then return nil end
    state.chars = state.chars or {}
    local c = state.chars[id]
    if type(c) ~= "table" then
        c = blankChar()
        state.chars[id] = c
    end
    if not c.loaded then hydrate(c, id) end
    c.used = tonumber(c.used) or 0
    c.gen = tonumber(c.gen) or 0
    c.grudge = tonumber(c.grudge) or 0
    return c, id
end

function SC.State.Save(state)
    return SC.Persist.Save(state)
end

-- ---- 写入（同时改状态，保证读档不丢） --------------------------------------
function SC.State.SetUsed(state, guid, n)
    local c, id = SC.State.Char(state, guid)
    if not c then return end
    c.used = math.max(0, math.min(SC.UsesPerRest(), tonumber(n) or 0))
    SC.Persist.SetUsed(id, c.used)
end

function SC.State.SetTier(state, guid, tier)
    local c, id = SC.State.Char(state, guid)
    if not c then return end
    c.tier = tonumber(tier)
    SC.Persist.SetTier(id, c.tier)
    if c.tier ~= nil then
        c.rewards = c.rewards or { tier = c.tier, skills = {}, results = {} }
        c.rewards.tier = c.tier
    else
        c.rewards = nil
    end
end

function SC.State.SetGrudge(state, guid, n)
    local c, id = SC.State.Char(state, guid)
    if not c then return end
    c.grudge = math.max(0, math.min(3, tonumber(n) or 0))
    SC.Persist.SetGrudge(id, c.grudge)
end

-- 长休：次数归零 + 未领取奖励作废（设计 §2「技能失效」）
function SC.State.ResetDaily(state, guid)
    SC.State.SetUsed(state, guid, 0)
    SC.State.SetTier(state, guid, nil)
    local c = SC.State.Char(state, guid)
    if c then c.rewards = nil end
    return c
end

return SC.State
