-- 多人支持（设计 §8；§2「自建角色判定」）
--
-- 职责：
--   1) 枚举「每个玩家自己的角色」（avatar）：原版 DB_Avatars + ECS tag `Avatar`
--      （eoc::tag::AvatarComponent）。同伴 / 雇佣兵不是 avatar，天然排除；
--      单机时只有 host 一个 avatar，行为与旧版一致。
--   2) 新 avatar 建立 / 玩家加入 / 读档 / 进图时，按角色补发熔炉行囊（复用
--      SC.Crucible.SetupChar，不复制发放逻辑）；已发过的角色跳过。
--   3) 行囊 → 主人的反查（ItemGuard 多袋归位用）。
--
-- 不轮询：只在事件里做增量；没有新的周期任务。
-- 证据（详见交接说明）：
--   * `UserAvatarCreated(_UserID, _Avatar, _Daisy)`（arity 3）——原版注释
--     “New player joins an ongoing session”（goals.raw，Z_Shared_CharacterCreation）。
--   * `DB_Avatars` 由原版维护：AVATAR tag + DB_Players → DB_Avatars，读档时重建
--     （goals.raw “Avatar Tracking / For Story Reloads”）。
--   * `eoc::tag::AvatarComponent`（Lua 名 "Avatar"）在 BG3Extender
--     GameDefinitions/Components/Data.h:448；EasyCheat 用 entity.Avatar 判 avatar。
--   * `CharacterSelectedForUser`（arity 2）只在建角色时触发；
--     `HenchmanSelected`（arity 2）是雇佣兵专用路径，不发 AVATAR tag。
SC = SC or {}
SC.Multiplayer = SC.Multiplayer or {}

-- 本会话已对账过的角色（SessionLoaded 时清空；跨会话靠 state.chars[id].granted）
SC.Multiplayer.synced = SC.Multiplayer.synced or {}

local function short(guid)
    local u = SC.NormCharId(guid)
    if u then return string.sub(u, 1, 8) end
    return tostring(guid)
end

local function log(msg)
    SC.Log("mp: " .. tostring(msg))
end

local function save()
    pcall(SC.SaveLog)
end

-- ---------------------------------------------------------------------------
-- 枚举 / 判定
-- ---------------------------------------------------------------------------
-- 返回：玩家自己的角色（avatar）guid 列表（已归一化、去重、排序）。
-- 枚举失败时至少回退 host（等价单机行为）。
function SC.Multiplayer.Avatars()
    local out, seen = {}, {}

    local function add(v)
        local u = SC.NormCharId(v)
        if not u or seen[u] then return end
        -- DB / 组件里可能有已经不存在（或本图没加载）的旧条目：跳过，留给后续重试
        if not SC.EntityExists(u) then return end
        -- avatar 触发器之类不是角色；IsCharacter 不可用时不做排除（保守保留）
        local okC, isChar = pcall(Osi.IsCharacter, u)
        if okC and tonumber(isChar) == 0 then return end
        seen[u] = true
        out[#out + 1] = u
    end

    -- 1) Osiris 的 DB_Avatars：原版维护的“玩家 avatar”集合（含 origin 主角，
    --    不含同伴/雇佣兵；读档后由 story 的 “For Story Reloads” 规则重建）
    local okD, rows = pcall(function() return Osi.DB_Avatars:Get(nil) end)
    if okD and type(rows) == "table" then
        for _, row in ipairs(rows) do
            if type(row) == "table" then add(row[1]) else add(row) end
        end
    end

    -- 2) ECS tag：eoc::tag::AvatarComponent（Lua 名 "Avatar"）
    local okE, ents = pcall(function()
        return Ext.Entity.GetAllEntitiesWithComponent("Avatar")
    end)
    if okE and type(ents) == "table" then
        for _, e in pairs(ents) do
            local okU, u = pcall(function() return e.Uuid.EntityUuid end)
            if okU and u then add(u) end
        end
    end

    -- 3) 兜底：至少保留 host（单机 = 旧行为）
    if #out == 0 then add(SC.Host()) end

    table.sort(out)

    -- 多人时每会话打一行（单人不打）：方便双人测试核对枚举
    if #out > 1 and not SC.Multiplayer.avatarsLogged then
        SC.Multiplayer.avatarsLogged = true
        local parts = {}
        for _, guid in ipairs(out) do
            local uid = "?"
            local okU, v = pcall(Osi.GetReservedUserID, guid)
            if okU then uid = tostring(tonumber(v) or "?") end
            parts[#parts + 1] = short(guid) .. "@" .. uid
        end
        log("avatars n=" .. tostring(#out) .. " " .. table.concat(parts, ","))
        save()
    end
    return out
end

-- 是否玩家自己的角色（avatar）
function SC.Multiplayer.IsAvatar(guid)
    local u = SC.NormCharId(guid)
    if not u then return false end
    local okE, ent = pcall(Ext.Entity.Get, u)
    if okE and ent then
        local okA, comp = pcall(function() return ent.Avatar end)
        if okA and comp ~= nil then return true end
    end
    for _, a in ipairs(SC.Multiplayer.Avatars()) do
        if a == u then return true end
    end
    return false
end

-- 记录「某角色当前的行囊 uuid」。ItemGuard 补发新袋子后要同步，
-- 否则 BagOwner() 还指着已经删掉的旧袋子。
function SC.Multiplayer.SetBag(guid, bagUuid)
    local g = SC.NormCharId(guid)
    local u = SC.NormCharId(bagUuid)
    if not (g and u) then return end
    local okS, state = pcall(SC.State.Load)
    if not okS or type(state) ~= "table" then return end
    local okC, c = pcall(SC.State.Char, state, g)
    if okC and type(c) == "table" then c.bag = u end
end

-- 行囊 uuid → 主人 guid（拿不到返回 nil，调用方再退回旧兜底）
function SC.Multiplayer.BagOwner(bagUuid)
    local u = SC.NormCharId(bagUuid)
    if not u then return nil end
    local okS, state = pcall(SC.State.Load)
    if not okS or type(state) ~= "table" then return nil end
    for guid, c in pairs(state.chars or {}) do
        if type(c) == "table" and type(c.bag) == "string"
            and string.lower(c.bag) == u then
            return guid
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- 发放 / 对账
-- ---------------------------------------------------------------------------
-- SyncBags(reason [, onlyGuid])
--   * onlyGuid 给了：只处理该角色（且必须是 avatar；不是就静默跳过）
--   * 没给：处理所有 avatar
--   * 已 granted / 本会话已 synced 的跳过
-- 返回：本次真正做了完整初始化的角色数, 检查过的角色数
function SC.Multiplayer.SyncBags(reason, onlyGuid)
    if not (SC.Server and SC.Server.sessionLoaded) then return 0, 0 end
    local state = SC.State and SC.State.Load and SC.State.Load()
    if type(state) ~= "table" then return 0, 0 end

    local list
    if onlyGuid then
        local u = SC.NormCharId(onlyGuid)
        if not u or not SC.Multiplayer.IsAvatar(u) then return 0, 0 end
        list = { u }
    else
        list = SC.Multiplayer.Avatars()
    end

    local checked, granted = 0, 0
    for _, guid in ipairs(list) do
        checked = checked + 1
        local c = nil
        local okC, cc = pcall(SC.State.Char, state, guid)
        if okC then c = cc end
        local done = SC.Multiplayer.synced[guid] == true
            or (type(c) == "table" and c.granted == true)
        if not done then
            local ok, res, light = pcall(SC.Crucible.SetupChar, guid, state)
            if not ok then
                log("setup error char=" .. short(guid) .. " reason=" .. tostring(reason)
                    .. " err=" .. tostring(res))
                save()
            elseif res then
                SC.Multiplayer.synced[guid] = true
                if not light then
                    granted = granted + 1
                    log("bag char=" .. short(guid) .. " bag="
                        .. tostring((c and c.bag) or "?")
                        .. " reason=" .. tostring(reason))
                    save()
                end
            else
                -- 模板缺失 / 背包不可写：留给 setup 重试和下一次事件
                log("no bag char=" .. short(guid) .. " reason=" .. tostring(reason))
                save()
            end
        end
    end
    if granted > 0 then pcall(SC.State.Save, state) end
    return granted, checked
end

-- 新会话（读档 / 新游戏）：清本会话缓存
function SC.Multiplayer.Reset(reason)
    SC.Multiplayer.synced = {}
    SC.Multiplayer.avatarsLogged = nil
    log("reset " .. tostring(reason))
end

-- ---------------------------------------------------------------------------
-- 安装（事件驱动；Server/Init.lua 里 pcall(SC.Multiplayer.Install)）
-- ---------------------------------------------------------------------------
function SC.Multiplayer.Install()
    if SC.Multiplayer.installed then return end
    SC.Multiplayer.installed = true

    local function osi(name, arity, fn)
        local ok, err = pcall(Ext.Osiris.RegisterListener, name, arity, "after", fn)
        log("listener " .. name .. "(" .. tostring(arity) .. ") ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end

    local function later(ms, reason, guid)
        Ext.Timer.WaitForRealtime(ms, function()
            pcall(SC.Multiplayer.SyncBags, reason, guid)
        end)
    end

    -- 读档 / 新会话（真正的首次发放由 setupAttempt → SetupAll 做；这里只补漏）
    pcall(function()
        Ext.Events.SessionLoaded:Subscribe(function()
            SC.Multiplayer.Reset("session")
            later(10000, "session+10s")
        end)
    end)

    -- 进图（角色实体这时才齐全）
    osi("LevelGameplayStarted", 2, function(level)
        if type(level) == "string" and string.find(level, "SYS_CC") then return end
        later(4000, "level+4s")
    end)

    -- 新 avatar 建立：原版注释 “New player joins an ongoing session”
    osi("UserAvatarCreated", 3, function(_, avatar)
        local g = SC.NormCharId(avatar)
        if not g then
            later(1500, "avatar?")
            return
        end
        later(800, "avatar+0.8s", g)
        later(4000, "avatar+4s", g)
    end)

    -- 玩家连上（可能还在 CC、没有 avatar；真正发放在 UserAvatarCreated）
    osi("UserConnected", 3, function()
        later(4000, "user+4s")
    end)

    -- 角色被分配给某个用户（掉线重连 / 把已存在角色交给玩家）
    osi("CharacterReservedUserIDChanged", 3, function(ch, _, newUser)
        local g = SC.NormCharId(ch)
        if not g then return end
        local n = tonumber(newUser)
        if n and n > 0 then later(3000, "reassign+3s", g) end
    end)

    -- 入队（同伴/雇佣兵也会触发；SyncBags 内部用 IsAvatar 过滤，不会误发）
    osi("CharacterJoinedParty", 1, function(ch)
        local g = SC.NormCharId(ch)
        if not g then return end
        later(1000, "join+1s", g)
    end)

    save()
end

return SC.Multiplayer
