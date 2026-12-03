-- 命运编织（设计 §5.4 #5）：每长休 3 次，豁免失败时可使用反应改为大成功（自然 20）。
--
-- 实现（0.105.0 起）：
--   * 反应界面只显示 1 条 SCR_Interrupt_Fate；
--   * 次数用行动资源 SCR_FatePoint（3 点）表示；充能被动 SCR_PB_05_C1 同时负责
--     UnlockInterrupt（由 PermDraw 的 charges 机制发放）；
--   * 归零时卸下充能被动 → 反应从列表消失；长休卸下再装回 → 重置 3 点。
-- 2026-11-30：旧存档不迁移，删掉 INIT/M2 标记与 SCR_FATE_* 状态清理逻辑。
SC = SC or {}
SC.Fate = SC.Fate or {}

local PASSIVE = "SCR_PB_05"
local CHARGE_PASSIVE = "SCR_PB_05_C1"
local RESOURCE = "SCR_FatePoint"
local INTERRUPT = "SCR_Interrupt_Fate"

local lastGrant = {}    -- guid -> os.time() 秒（防轮询在刚发放时误判为空）
local seenPositive = {} -- guid -> true（确认资源真的注册成功过）

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function addPassive(guid, id)
    if hasPassive(guid, id) then return false end
    return pcall(Osi.AddPassive, guid, id)
end

local function removePassive(guid, id)
    pcall(Osi.RemovePassive, guid, id)
end

local function resourceValue(guid)
    local ok, v = pcall(Osi.GetActionResourceValuePersonal, guid, RESOURCE, 0)
    if not ok then return nil, tostring(v) end
    local n = tonumber(v)
    if n == nil then return nil, tostring(v) end
    return n
end

local function logResource(guid, tag)
    local n, err = resourceValue(guid)
    if n == nil then
        SC.Log("fate: " .. tag .. " resource=? (" .. tostring(err) .. ") guid=" .. tostring(guid))
        return nil
    end
    if n > 0 then seenPositive[guid] = true end
    local hint = ""
    if n == 0 and not seenPositive[guid] then
        hint = " (SCR_FatePoint 可能没注册)"
    end
    SC.Log("fate: " .. tag .. " resource=" .. tostring(n) .. hint
        .. " guid=" .. tostring(guid))
    return n
end

-- 重新发放 3 点：先卸下充能被动，再装回
local function refreshCharges(guid, tag)
    removePassive(guid, CHARGE_PASSIVE)
    lastGrant[guid] = os.time()
    Ext.Timer.WaitFor(80, function()
        addPassive(guid, CHARGE_PASSIVE)
        Ext.Timer.WaitFor(400, function()
            logResource(guid, tag)
            SC.SaveLog()
        end)
    end)
end

-- 次数用完：卸下充能被动，反应从界面消失
local function exhaust(guid, tag)
    lastGrant[guid] = nil
    removePassive(guid, CHARGE_PASSIVE)
    SC.Log("fate: " .. tag .. " -> 0/3, interrupt removed (" .. tostring(guid) .. ")")
    SC.SaveLog()
end

-- PermDraw 发放 #5 时回调（充能被动已由 charges 机制发放，这里只记时间/打日志）
function SC.Fate.OnGranted(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    lastGrant[guid] = os.time()
    Ext.Timer.WaitFor(400, function()
        logResource(guid, "granted 3/3")
        SC.SaveLog()
    end)
end

function SC.Fate.ResetDaily(guid)
    guid = SC.NormCharId(guid)
    if not guid or not hasPassive(guid, PASSIVE) then return end
    refreshCharges(guid, "reset 3/3")
end

-- 轮询：万一 ReactionInterruptUsed 不触发，也能在 ~2 秒内把 0 点的人摘掉反应。
local function poll()
    for _, guid in ipairs(SC.PartyMembers()) do
        if hasPassive(guid, PASSIVE) and hasPassive(guid, CHARGE_PASSIVE) then
            local n = resourceValue(guid)
            if n ~= nil then
                if n > 0 then
                    seenPositive[guid] = true
                elseif seenPositive[guid] and n <= 0 then
                    local t = lastGrant[guid]
                    if not t or (os.time() - t) >= 3 then
                        exhaust(guid, "poll")
                    end
                end
            end
        end
    end
    Ext.Timer.WaitFor(2000, poll)
end

local function onInterruptUsed(object, interruptId)
    local guid = SC.NormCharId(object)
    if not guid then return end
    if not hasPassive(guid, PASSIVE) then return end
    SC.Log("fate: reaction interrupt used id=" .. tostring(interruptId) .. " by " .. guid)
    SC.SaveLog()
    if tostring(interruptId) ~= INTERRUPT then return end
    Ext.Timer.WaitFor(600, function()
        local n = resourceValue(guid)
        if n == nil then
            SC.Log("fate: used, resource read failed")
        elseif n <= 0 and seenPositive[guid] then
            exhaust(guid, "used")
        else
            SC.Log("fate: used, remaining=" .. tostring(n))
        end
        SC.SaveLog()
    end)
end

function SC.Fate.Install()
    local ok, err = pcall(function()
        Ext.Osiris.RegisterListener("ReactionInterruptUsed", 3, "after", onInterruptUsed)
    end)
    SC.Log("osi listener ReactionInterruptUsed 3 ok=" .. tostring(ok)
        .. (ok and "" or (" err=" .. tostring(err))))
    Ext.Timer.WaitFor(3000, poll)
    SC.Log("fate: installed (resource=" .. RESOURCE .. " interrupt=" .. INTERRUPT .. ")")
end

return SC.Fate
