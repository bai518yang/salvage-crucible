-- 滑腻咒印（#7）
--
-- 设计 v3.2 §6.4 #7：
--   移动 >1m 时进行纯 d20 豁免（不加属性调整值/熟练）对 DC6；
--   失败倒伏并中断移动；每回合最多 1 次。
--
-- 实现：
--   * A = 可见被动 SCR_PB_DB_07（角色界面「重要特性」）。
--   * A* = 战斗状态 SCR_DB_07_C（SC.Debuffs 进战挂、脱战摘）。
--   * 200ms 一个循环轮询，只处理同时有 A + A*、在战斗中、且本回合未判定的队员：
--     Osi.GetPosition(guid) -> (x,y,z)，累计水平位移（x/z）；
--     任何水平位移都累计（跳跃/传送也按实际位移计入）；累计 >1m 判定一次。
--   * 判定：math.random(1,20)，d20 < 6 失败。
--     成功 ApplyStatus(SCR_DB_07_LOG_PASS,0.2,1)，失败 ApplyStatus(PRONE,6) +
--     ApplyStatus(SCR_DB_07_LOG_FAIL,0.2,1)；结果通过短时状态进战斗记录，不弹框。
--   * TurnStarted(1) 重置该角色；LeftCombat(2)/SessionLoaded 清状态。
--   * 判定后本回合不再检测。
SC = SC or {}
SC.Debuff07 = SC.Debuff07 or {}

local A_PASSIVE = "SCR_PB_DB_07"
local A_STATUS = "SCR_DB_07_C"
local POLL_MS = 200
local MOVE_THRESHOLD = 1.0
local JITTER_EPSILON = 0.01

local state = SC.Debuff07.state or {}
SC.Debuff07.state = state

local warned = {}

local function log(s)
    SC.Log("debuff07: " .. tostring(s))
    SC.SaveLog()
end

local function warnOnce(key, s)
    if warned[key] then return end
    warned[key] = true
    log(s)
end

local function shortGuid(v)
    local u = SC.NormCharId(v)
    if u then return string.sub(u, 1, 8) end
    return tostring(v)
end

local function hasPassive(guid, id)
    local ok, v = pcall(Osi.HasPassive, guid, id)
    return ok and tonumber(v) == 1
end

local function hasStatus(guid, id)
    local ok, v = pcall(Osi.HasActiveStatus, guid, id)
    if ok and tonumber(v) == 1 then return true end
    ok, v = pcall(Osi.HasAppliedStatus, guid, id)
    return ok and tonumber(v) == 1
end

local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    return ok and tonumber(v) == 1
end

local function judge(guid, s)
    s.judged = true
    local dc = 6
    local roll = math.random(1, 20)
    local pass = roll >= dc
    log(string.format("judge guid=%s accum=%.2f d20=%d dc=%d %s",
        shortGuid(guid), s.accum, roll, dc, pass and "pass" or "fail"))

    if not pass then
        local okA, errA = pcall(Osi.ApplyStatus, guid, "PRONE", 6)
        log("prone guid=" .. shortGuid(guid) .. " ok=" .. tostring(okA)
            .. (okA and "" or (" err=" .. tostring(errA))))
    end

    local logStatus = pass and "SCR_DB_07_LOG_PASS" or "SCR_DB_07_LOG_FAIL"
    local okL, errL = pcall(Osi.ApplyStatus, guid, logStatus, 0.2, 1)
    log("combatlog " .. logStatus .. " guid=" .. shortGuid(guid)
        .. " ok=" .. tostring(okL)
        .. (okL and "" or (" err=" .. tostring(errL))))
end

local function tick()
    local okM, members = pcall(SC.PartyMembers)
    if not okM or type(members) ~= "table" then return end

    for _, guid in ipairs(members) do
        if hasPassive(guid, A_PASSIVE) and hasStatus(guid, A_STATUS) and inCombat(guid) then
            local s = state[guid]
            if not s then
                s = { x = nil, z = nil, accum = 0, judged = false }
                state[guid] = s
            end
            if not s.judged then
                local okP, x, y, z = pcall(Osi.GetPosition, guid)
                x, z = tonumber(x), tonumber(z)
                if not okP or not x or not z then
                    warnOnce("pos|" .. guid, "GetPosition failed guid=" .. shortGuid(guid)
                        .. " ok=" .. tostring(okP) .. " x=" .. tostring(x)
                        .. " z=" .. tostring(z))
                elseif s.x == nil or s.z == nil then
                    s.x, s.z = x, z
                else
                    local dx, dz = x - s.x, z - s.z
                    local d = math.sqrt(dx * dx + dz * dz)
                    s.x, s.z = x, z
                    if d ~= d then
                        s.accum = 0
                        log("NaN position reset guid=" .. shortGuid(guid))
                    elseif d > JITTER_EPSILON then
                        s.accum = s.accum + d
                        if s.accum > MOVE_THRESHOLD then
                            log(string.format(
                                "threshold guid=%s accum=%.2f pos=(%.2f,%.2f)",
                                shortGuid(guid), s.accum, x, z))
                            judge(guid, s)
                        end
                    end
                end
            end
        else
            state[guid] = nil
        end
    end
end

local function loop()
    local ok, err = pcall(tick)
    if not ok then warnOnce("tick", "tick error " .. tostring(err)) end
    Ext.Timer.WaitFor(POLL_MS, loop)
end

local function onTurnStarted(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    if state[guid] then
        state[guid] = nil
        log("turn start reset guid=" .. shortGuid(guid))
    end
end

local function onLeftCombat(obj)
    local guid = SC.NormCharId(obj)
    if not guid then return end
    if state[guid] then
        state[guid] = nil
        log("left combat reset guid=" .. shortGuid(guid))
    end
end

function SC.Debuff07.Install()
    if SC.Debuff07.installed then
        log("install skipped (already installed)")
        return
    end
    SC.Debuff07.installed = true

    local okTurn, errTurn = pcall(function()
        Ext.Osiris.RegisterListener("TurnStarted", 1, "after", function(obj)
            local ok, err = pcall(onTurnStarted, obj)
            if not ok then log("TurnStarted handler error " .. tostring(err)) end
        end)
    end)

    local okLeft, errLeft = pcall(function()
        Ext.Osiris.RegisterListener("LeftCombat", 2, "after", function(obj)
            local ok, err = pcall(onLeftCombat, obj)
            if not ok then log("LeftCombat handler error " .. tostring(err)) end
        end)
    end)

    local okSession, errSession = pcall(function()
        Ext.Events.SessionLoaded:Subscribe(function()
            state = {}
            SC.Debuff07.state = state
            log("session loaded: state cleared")
        end)
    end)

    log("install TurnStarted/1 ok=" .. tostring(okTurn)
        .. " LeftCombat/2 ok=" .. tostring(okLeft)
        .. " SessionLoaded ok=" .. tostring(okSession)
        .. (okTurn and "" or (" errTurn=" .. tostring(errTurn)))
        .. (okLeft and "" or (" errLeft=" .. tostring(errLeft)))
        .. (okSession and "" or (" errSession=" .. tostring(errSession))))

    if not (okTurn and okLeft and okSession) then
        SC.Debuff07.installed = false
        log("install failed: listeners not all registered")
        return
    end

    Ext.Timer.WaitFor(POLL_MS, loop)
    log("poll loop started every " .. tostring(POLL_MS) .. "ms")
end

return SC.Debuff07
