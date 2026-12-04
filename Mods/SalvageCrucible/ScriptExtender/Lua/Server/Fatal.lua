-- 致命升级（设计 v3.2 §6.5）
--
-- 3 抽全部大失败时，从战斗类（1–11）里选一个升级：
--   1) 本次抽到战斗类 → 随机选一个；
--   2) 本次多个战斗类 → 同 1（随机）；
--   3) 本次全非战斗类 → 在“本次成功施加 debuff 的成员”中随机选 anchor，
--      升级该成员已有的随机战斗类；
--   4) anchor 仍无战斗类 → 从战斗类池随机赋予 1 个（不做 6 条上限检查，仍不可重复）。
-- 已致命再次命中 → 幂等，保持 10 回合，不叠加、不改选。
--
-- 持久化：SC.Debuffs.SetFatal / IsFatal 使用隐藏状态 SCR_FATAL_DB_01..11，
-- 随存档保留，长休由 SC.Debuffs.Clear 清除。本模块无 Install / 监听 / 定时器。
SC = SC or {}
SC.Fatal = SC.Fatal or {}

local function log(msg)
    SC.Log("fatal: " .. tostring(msg))
end

local function short(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return string.sub(tostring(v), 1, 12)
end

local function findDebuff(id)
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.id == id then return d end
    end
    return nil
end

local function owns(guid, d)
    local ok, v = pcall(SC.Debuffs.Owns, guid, d)
    return ok and v == true
end

-- 角色显示名：优先 Osi.GetDisplayName（Hunter.lua 同款），取不到回退 8 位 guid。
local function charName(guid)
    local ok, name = pcall(Osi.GetDisplayName, guid)
    if ok and type(name) == "string" and name ~= "" then
        local n = SC.Text(name, name)
        if type(n) == "string" and n ~= "" then return n end
    end
    return string.sub(tostring(guid or "?"), 1, 8)
end

-- 本次成功施加 debuff 的成员里随机选 anchor；一条都没有则回退到献祭者。
local function pickAnchor(applied, actorGuid)
    local seen, list = {}, {}
    for _, a in ipairs(applied or {}) do
        if type(a) == "table" and a.member and not seen[a.member] then
            seen[a.member] = true
            list[#list + 1] = a.member
        end
    end
    if #list > 0 then
        return list[math.random(#list)], "applied"
    end
    local actor = SC.NormCharId(actorGuid) or actorGuid
    if actor then return actor, "actor" end
    return nil, nil
end

-- 写升级标记；成功返回 true（nil 视为成功，只有显式 false 才算失败）。
local function setUpgrade(member, d)
    local ok, err = SC.Debuffs.SetFatal(member, d.id, true)
    if ok == false then
        log("skip member=" .. short(member) .. " id=" .. d.id
            .. " setFatal failed: " .. tostring(err))
        return false
    end
    return true
end

-- 升级/幂等；返回给献祭汇总的提示文本。
local function upgrade(member, d, reason)
    if SC.Debuffs.IsFatal(member, d.id) then
        log("already fatal member=" .. short(member) .. " id=" .. d.id
            .. " reason=" .. reason)
        return string.format("致命：%s 的「%s」已是每场战斗 10 回合",
            charName(member), SC.Debuffs.NameOf(d.id)), member, d.id
    end
    if not setUpgrade(member, d) then return nil end
    log("upgrade member=" .. short(member) .. " id=" .. d.id
        .. " reason=" .. reason)
    return string.format("致命升级：%s 的「%s」每场战斗持续 10 回合",
        charName(member), SC.Debuffs.NameOf(d.id)), member, d.id
end

-- 入口：applied = { { member = guid, id = "SCR_DB_xx" }, ... }（本次 ApplyOne 成功项）
-- 返回一行提示文本；无目标/失败返回 nil。
function SC.Fatal.Resolve(state, applied, actorGuid)
    if type(SC.Debuffs) ~= "table"
        or type(SC.Debuffs.IsFatal) ~= "function"
        or type(SC.Debuffs.SetFatal) ~= "function"
        or type(SC.Debuffs.ApplyTo) ~= "function" then
        log("skip (SC.Debuffs fatal helpers missing; patch not applied)")
        pcall(SC.SaveLog)
        return nil
    end

    applied = type(applied) == "table" and applied or {}

    -- 1/2：本次抽到的战斗类，随机一个
    local thisDraw = {}
    for _, a in ipairs(applied) do
        if type(a) == "table" and a.member and a.id then
            local d = findDebuff(a.id)
            if d and d.combat then
                thisDraw[#thisDraw + 1] = { member = a.member, d = d }
            end
        end
    end
    if #thisDraw > 0 then
        local pick = thisDraw[math.random(#thisDraw)]
        local text, who, fid = upgrade(pick.member, pick.d, "this-draw")
        pcall(SC.SaveLog)
        return text, who, fid
    end

    -- anchor：本次成功施加者中随机；全失败回退献祭者
    local anchor, anchorSrc = pickAnchor(applied, actorGuid)
    if not anchor then
        log("skip reason=no-anchor")
        pcall(SC.SaveLog)
        return nil
    end

    -- 3：anchor 已有的战斗类，随机一个
    local owned = {}
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.combat and owns(anchor, d) then
            owned[#owned + 1] = d
        end
    end
    if #owned > 0 then
        local d = owned[math.random(#owned)]
        local text, who, fid = upgrade(anchor, d, "existing")
        pcall(SC.SaveLog)
        return text, who, fid
    end

    -- 4：从战斗类池随机赋予 1 个（不做 6 条上限检查，只排除已拥有）
    local pool = {}
    for _, d in ipairs(SC.DEBUFFS or {}) do
        if d.combat and not owns(anchor, d) then
            pool[#pool + 1] = d
        end
    end
    if #pool == 0 then
        log("skip member=" .. short(anchor) .. " reason=no-pool anchor=" .. anchorSrc)
        pcall(SC.SaveLog)
        return nil
    end
    local d = pool[math.random(#pool)]
    local okA, errA = SC.Debuffs.ApplyTo(state, anchor, d.id)
    if not okA then
        log("skip member=" .. short(anchor) .. " id=" .. d.id
            .. " reason=grant apply failed: " .. tostring(errA))
        pcall(SC.SaveLog)
        return nil
    end
    if not setUpgrade(anchor, d) then
        pcall(SC.SaveLog)
        return nil
    end
    log("grant member=" .. short(anchor) .. " id=" .. d.id
        .. " reason=grant anchor=" .. anchorSrc)
    pcall(SC.SaveLog)
    return string.format("致命升级：%s 获得「%s」（每场战斗 10 回合）",
        charName(anchor), SC.Debuffs.NameOf(d.id)), anchor, d.id
end

return SC.Fatal
