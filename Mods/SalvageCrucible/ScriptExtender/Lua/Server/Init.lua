-- SalvageCrucible P1b server init: 事件接线 / 会话与关卡触发 / 诊断。
SC = SC or {}
SC.Server = SC.Server or {}

Ext.Require("Server/Persist.lua")
Ext.Require("Server/State.lua")
Ext.Require("Server/ModConsumables.lua")
Ext.Require("Server/Rewards.lua")
Ext.Require("Server/Debuffs.lua")
Ext.Require("Server/Fatal.lua")
Ext.Require("Server/Debuff05.lua")
Ext.Require("Server/Debuff06.lua")
Ext.Require("Server/Debuff11.lua")
Ext.Require("Server/Debuff16.lua")
Ext.Require("Server/Fate.lua")
Ext.Require("Server/PermDraw.lua")
Ext.Require("Server/Hunter.lua")
Ext.Require("Server/Resonance.lua")
Ext.Require("Server/Chaos.lua")

Ext.Require("Server/Crucible.lua")
Ext.Require("Server/Multiplayer.lua")
Ext.Require("Server/Ember.lua")
Ext.Require("Server/Gift.lua")
Ext.Require("Server/Ward.lua")
Ext.Require("Server/Aura.lua")
Ext.Require("Server/ArcaneDice.lua")
Ext.Require("Server/IronStacks.lua")
Ext.Require("Server/Debuff07.lua")
Ext.Require("Server/Debuff08.lua")
Ext.Require("Server/Debuff09.lua")
Ext.Require("Server/Debuff10.lua")
Ext.Require("Server/Debuff17.lua")
Ext.Require("Server/Debuff18.lua")
Ext.Require("Server/Debuff19.lua")
Ext.Require("Server/ItemGuard.lua")

pcall(SC.Ember.Install)
pcall(SC.Aura.Start)
pcall(SC.ArcaneDice.Install)   -- #2 首次伤害骰数翻倍
pcall(SC.Fate.Install)         -- #5 反应/行动资源管理（归零摘反应）
pcall(SC.Hunter.Install)       -- #13 猎印叠层
pcall(SC.Resonance.Install)    -- #18 受击 DC15 豁免（失败停演奏）
pcall(SC.Chaos.Install)       -- #10 混沌浪潮（50% 反制 + 随机法术免费版）
pcall(SC.Debuffs.Install)     -- debuff A*：战斗开始挂/脱战摘（5 回合）
pcall(SC.Debuff05.Install)    -- #5 奥术紊乱：施法后 AC -1 到自身下回合
pcall(SC.Debuff06.Install)    -- #6 元素易伤：受击额外 2 点元素伤害
pcall(SC.Debuff11.Install)    -- #11 幽灵缠身：回合开始 15% 目盲
pcall(SC.Debuff16.Install)    -- #16 元素失控：施法 1d4 元素自伤

pcall(SC.IronStacks.Install)    -- #1 旧版状态残留清理（cleanup-only）
pcall(SC.Debuff07.Install)      -- #7 滑腻：脚本 d20 + 移动轮询
pcall(SC.Debuff08.Install)      -- #8 火线暴露：武器攻击后 25%
pcall(SC.Debuff09.Install)      -- #9 灵魂燃烧：回合开始随机分支
pcall(SC.Debuff10.Install)      -- #10 诅咒回响：施法后 50%
pcall(SC.Debuff17.Install)      -- #17 狂饮暴食：献祭解除确认框 + 补给扣除
pcall(SC.Debuff18.Install)      -- #18 孤独恐惧：12m 孤立判定 + 1d4 心灵
pcall(SC.Debuff19.Install)      -- #19 贪婪咒印：拾取金币 25% 3d10 力场
pcall(SC.ItemGuard.Install)     -- 物品保护：丢弃/营地箱回收 + 读档自检（模板/stats 已固化）
pcall(SC.Multiplayer.Install)

local setupAttempts = 0

local function tracebackOf(err)
    local ok, tb = pcall(function()
        return debug.traceback(tostring(err), 2)
    end)
    if ok and type(tb) == "string" then return tb end
    return tostring(err)
end

-- ---------------------------------------------------------------------------
-- setup
-- ---------------------------------------------------------------------------
-- 轻量确认：本会话已经完整初始化过（行囊已发、标记已写），后续的过图/定时触发
-- 只补一次献祭技能（AddSpell 幂等，顺便修复洗点后被清掉的情况），
-- 不再扫描背包、不再写状态快照、不再清理技能。
local function lightSetup(reason)
    local list = nil
    if SC.Multiplayer and SC.Multiplayer.Avatars then
        local okM, res = pcall(SC.Multiplayer.Avatars)
        if okM and type(res) == "table" then list = res end
    end
    if not list or #list == 0 then
        local host = SC.Host()
        if not host then
            SC.Log("setup light skipped (no host) reason=" .. tostring(reason))
            return
        end
        list = { host }
    end
    for _, guid in ipairs(list) do
        local okSpell = pcall(Osi.AddSpell, guid, SC.SKILL.SACRIFICE, 1, 1)
        SC.Log("setup: light char=" .. guid .. " spell=" .. tostring(okSpell)
            .. " reason=" .. tostring(reason))
    end
    -- 事件驱动的补漏：中途加入 / 上个会话漏发的 avatar（已发过的跳过）
    if SC.Multiplayer and SC.Multiplayer.SyncBags then
        pcall(SC.Multiplayer.SyncBags, "light:" .. tostring(reason))
    end
    SC.SaveLog()
end

local function setupAttempt(reason)
    if not SC.Server.sessionLoaded then
        SC.Log("setup skipped (session not loaded) reason=" .. tostring(reason))
        return
    end
    -- 已初始化过：只做轻量确认（不再重复完整初始化）
    if SC.Server.setupDone and reason ~= "force" then
        lightSetup(reason)
        return
    end
    setupAttempts = setupAttempts + 1
    SC.Log("setup #" .. setupAttempts .. " reason=" .. tostring(reason))
    SC.SaveLog()
    local ok, result = xpcall(function()
        local state = SC.State.Load()
        if not SC.Server.envLogged then
            SC.Server.envLogged = true
            pcall(function()
                SC.Log("env: GetTemplate=" .. type(Osi.GetTemplate)
                    .. " GetStackAmount=" .. type(Osi.GetStackAmount)
                    .. " ItemGetGoldValue=" .. type(Osi.ItemGetGoldValue)
                    .. " IsContainer=" .. type(Osi.IsContainer)
                    .. " IsStoryItem=" .. type(Osi.IsStoryItem)
                    .. " ApplyStatus=" .. type(Osi.ApplyStatus))
            end)
        end
        local success = SC.Crucible.SetupAll(state)
        SC.State.Save(state)
        return success
    end, tracebackOf)
    if not ok then
        SC.Log("setup error: " .. tostring(result))
    elseif result then
        SC.Server.setupDone = true
        SC.Log("setup ok")
    else
        SC.Log("setup incomplete (retry later)")
    end
    SC.SaveLog()
end

-- ---------------------------------------------------------------------------
-- Osiris events
-- ---------------------------------------------------------------------------
local function inCombat(guid)
    local ok, v = pcall(Osi.IsInCombat, guid)
    return ok and tonumber(v) == 1
end

local function onStatusApplied(character, status, source, args)
    if type(status) ~= "string" then return end
    local cg = SC.NormCharId(character)
    if not cg then return end
    if SC.Resonance and SC.Resonance.OnStatus then
        pcall(SC.Resonance.OnStatus, cg, status, true)
    end

    -- 诊断：演奏相关状态（#19 用它触发；若原版实际状态名不在这几个里，日志能看出来）
    local up = string.upper(status)
    if string.find(up, "FATE_", 1, true) then
        SC.Log("fate: charge applied " .. status .. " to " .. cg)
        SC.SaveLog()
    end
    if string.find(up, "PERFORM", 1, true) or string.find(up, "MUSIC", 1, true)
        or string.find(up, "INSTRUMENT", 1, true) or string.find(up, "SING", 1, true)
        or string.find(up, "RESONANCE", 1, true) then
        SC.Log("perform-status: " .. status .. " -> " .. cg)
        SC.SaveLog()
        -- #19：事件只负责「开始」（StatusApplied 已实测可用），结束后由轮询发现
        Ext.Timer.WaitFor(150, function() pcall(SC.Aura.OnPerform, cg) end)
        -- 1.2 秒后再读一次：确认 #19 被动在不在、演奏状态能不能被两个 API 读到
        Ext.Timer.WaitFor(1200, function()
            local pid = nil
            for _, d in ipairs((SC.Perms or {}).blue or {}) do
                if d.idx == 18 and d.levels and d.levels[1] then pid = d.levels[1].id end
            end
            local has19 = false
            if pid then
                local okP, v = pcall(Osi.HasPassive, cg, pid)
                has19 = okP and tonumber(v) == 1
            end
            local okA, vA = pcall(Osi.HasActiveStatus, cg, status)
            local okB, vB = pcall(Osi.HasAppliedStatus, cg, status)
            local okC, vC = pcall(Osi.HasPassive, cg, "SCR_PB_18")
            SC.Log("perform-diag: " .. status
                .. " has19=" .. tostring(has19)
                .. " passive19=" .. tostring(okC and vC or "err")
                .. " active=" .. tostring(okA and vA or "err")
                .. " applied=" .. tostring(okB and vB or "err"))
            SC.SaveLog()
        end)
    end

    if status == SC.MARKER.SACRIFICE then
        SC.Log("sacrifice triggered by " .. cg)
        pcall(Osi.RemoveStatus, cg, status)
        local ok, err = pcall(SC.Crucible.OnSacrifice, cg)
        if not ok then SC.Log("sacrifice handler error: " .. tostring(err)) end
        SC.SaveLog()
    elseif status == "DOWNED" then
        local okW, errW = pcall(SC.Ward.OnDowned, cg)
        if not okW then SC.Log("ward handler error: " .. tostring(errW)) end
        SC.SaveLog()
    elseif SC.REWARD_MARKERS[status] then
        SC.Log("reward skill used: " .. status .. " by " .. cg)
        local ok, err = pcall(SC.Rewards.OnRewardMarker, cg, status)
        if not ok then SC.Log("reward handler error: " .. tostring(err)) end
        SC.SaveLog()
    elseif status == SC.MARKER.LIQUID then
        pcall(Osi.RemoveStatus, cg, status)
        local ok, err = pcall(SC.Crucible.OnLiquidUsed, cg)
        if not ok then SC.Log("liquid handler error: " .. tostring(err)) end
        SC.SaveLog()
    elseif status == SC.MARKER.CONC_GOLD or status == SC.MARKER.CONC_PURPLE
        or status == SC.MARKER.CONC_BLUE then
        pcall(Osi.RemoveStatus, cg, status)
        local tier = "gold"
        if status == SC.MARKER.CONC_PURPLE then tier = "purple"
        elseif status == SC.MARKER.CONC_BLUE then tier = "blue" end
        local okE, errE = pcall(SC.PermDraw.OnEssenceUsed, cg, tier)
        if not okE then SC.Log("essence handler error: " .. tostring(errE)) end
        SC.SaveLog()
    end
end

local function onLongRest(character, level)
    local cg = SC.NormCharId(character)
    if not cg then return end
    SC.Log("long rest event for " .. cg .. " level=" .. tostring(level))
    local ok, err = pcall(SC.Rewards.OnLongRest, cg)
    if not ok then SC.Log("long rest handler error: " .. tostring(err)) end
    local state = SC.State.Load()
    -- 长休清空全部队伍成员（含营地看家）：UserCharacterLongRested 每个出战队员各触发一次，
    -- 用一次性守卫避免同一场长休重复扫全队。
    if not SC.Debuffs.restClearBusy then
        SC.Debuffs.restClearBusy = true
        Ext.Timer.WaitFor(5000, function() SC.Debuffs.restClearBusy = false end)
        local ok2, err2 = pcall(SC.Debuffs.ClearAll, state, "long-rest")
        if not ok2 then SC.Log("debuff clear error: " .. tostring(err2)) end
    end

    pcall(SC.Crucible.RefreshAffinity, cg)

    pcall(SC.Aura.Invalidate, cg)
    pcall(SC.Gift.OnLongRest, cg)
    pcall(SC.Persist.SetTalismanUsed, cg, false)
    pcall(SC.Ward.ResetDaily, cg)
    pcall(SC.Fate.ResetDaily, cg)   -- #5：每长休 3 次豁免大成功
    SC.SaveLog()
end

local function onLevelStarted(level, editor)
    local lv = tostring(level)
    SC.Log("LevelGameplayStarted " .. lv .. " editor=" .. tostring(editor))
    SC.SaveLog()
    Ext.Timer.WaitFor(2000, function() pcall(SC.Resonance.RefreshAll) end)
    Ext.Timer.WaitFor(3000, function() pcall(SC.Debuffs.SyncPassivesAll, "level+3s") end)
    if string.find(lv, "SYS_CC") then return end
    Ext.Timer.WaitFor(1500, function() pcall(setupAttempt, "level+1.5s") end)
    Ext.Timer.WaitFor(6000, function() pcall(setupAttempt, "level+6s") end)
end

-- ---------------------------------------------------------------------------
-- subscriptions
-- ---------------------------------------------------------------------------
local function subscribeEvents()
    local function sub(name, fn)
        local ok, err = pcall(function()
            Ext.Events[name]:Subscribe(fn)
        end)
        SC.Log("subscribe " .. name .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end

    sub("SessionLoaded", function()
        SC.Log("SessionLoaded")
        SC.Server.sessionLoaded = true
        SC.Server.setupDone = false
        SC.Crucible.busy = {}
        -- 读档/换档：丢掉上个存档的内存状态；真正的读取放到 setup 里
        -- （P1b 实测：在 SessionLoaded 回调里首次读 ModVars 会抛异常，
        --  一旦抛了就再也不会重试，持久化静默失效）
        SC.State.MEM.state = nil
        SC.Persist.lastDump = nil
        SC.SaveLog()
        Ext.Timer.WaitForRealtime(2000, function() pcall(setupAttempt, "session+2s") end)
        Ext.Timer.WaitForRealtime(8000, function() pcall(setupAttempt, "session+8s") end)
    end)

    sub("Tick", function()
        SC.Server.ticks = (SC.Server.ticks or 0) + 1
        local n = SC.Server.ticks
        if n % 300 == 0 and SC.Server.sessionLoaded and not SC.Server.setupDone then
            if n <= 6000 then
                pcall(setupAttempt, "tick" .. n)
            end
        end
        if n % 900 == 0 then pcall(SC.SaveLog) end
    end)
end

local function registerListeners()
    local function osi(name, arity, fn)
        local ok, err = pcall(function()
            Ext.Osiris.RegisterListener(name, arity, "after", fn)
        end)
        SC.Log("osi listener " .. name .. " " .. tostring(arity) .. " ok=" .. tostring(ok)
            .. (ok and "" or (" err=" .. tostring(err))))
    end
    -- 诊断：灵液/原液的使用事件是否可用（只记录我们自己的物品模板）
    osi("TemplateUseFinished", 2, function(item, who)
        local ok, raw = pcall(Osi.GetTemplate, item)
        if not ok or type(raw) ~= "string" then return end
        if string.find(raw, "5c10000", 1, true) then
            SC.Log("use-event: " .. tostring(raw) .. " by " .. tostring(who))
            SC.SaveLog()
        end
    end)
    osi("StatusApplied", 4, onStatusApplied)
    -- 诊断：#5 的三格充能被消耗/被长休清空时都能在日志里看到
    osi("StatusRemoved", 4, function(object, status)
        if type(status) == "string" and string.find(string.upper(status), "FATE_", 1, true) then
            SC.Log("fate: charge removed " .. status .. " from "
                .. tostring(SC.NormCharId(object)))
            SC.SaveLog()
        end
        if type(status) == "string" and SC.Resonance and SC.Resonance.OnStatus then
            local cg = SC.NormCharId(object)
            if cg then pcall(SC.Resonance.OnStatus, cg, status, false) end
        end
    end)
    osi("UserCharacterLongRested", 2, onLongRest)
    osi("LevelGameplayStarted", 2, onLevelStarted)
    -- #18：洗点/升级后角色属性与豁免熟练会变，重算选中的豁免属性
    osi("RespecCompleted", 1, function(character)
        local cg = SC.NormCharId(character)
        SC.Log("respec completed " .. tostring(cg))
        Ext.Timer.WaitFor(2000, function() pcall(SC.Resonance.RefreshOne, cg) end)
        SC.SaveLog()
    end)
    osi("LeveledUp", 1, function(character)
        local cg = SC.NormCharId(character)
        if not cg then return end
        Ext.Timer.WaitFor(1500, function() pcall(SC.Resonance.RefreshOne, cg) end)
    end)
end

-- ---------------------------------------------------------------------------
-- init (bootstrap: ModVars 必须在此处注册)
-- ---------------------------------------------------------------------------
local function init()
    SC.Log("P1d server init build=" .. tostring(SC.BUILD))
    registerListeners()
    subscribeEvents()
    pcall(SC.ArmLogForce, 300000)
    SC.SaveLog()
end

init()

return SC.Server
