-- 钢铁掌控（#1）· 旧版状态残留清理（0.97.0 起只剩这一件事）
-- 0.97.0 改为 stats 条件驱动：近战（HasUseCosts）每动作 1 次、远程（AttackingWithRangedWeapon）每击 1 次；
-- 不再需要 SCR_IRON_STACK 层数状态与回合事件。这里只在启动 3 秒后把旧存档/TEST 残留的状态摘掉。
SC = SC or {}
SC.IronStacks = SC.IronStacks or {}

local STATUS = "SCR_IRON_STACK"

local function log(s) SC.Log("ironstack: " .. s) SC.SaveLog() end

local function hasStatus(g, id)
    local ok, v = pcall(Osi.HasStatus, g, id)
    if not ok then return false end
    if v == true then return true end
    return tonumber(v) == 1
end

local function cleanup()
    local ok, list = pcall(SC.PartyMembers)
    if not ok or type(list) ~= "table" then return end
    for _, g in ipairs(list) do
        if hasStatus(g, STATUS) then
            pcall(Osi.RemoveStatus, g, STATUS)
            log("cleanup leftover " .. tostring(g):sub(1, 8))
        end
        -- 1.0.6：坚韧刻印上限从 10 层改为 5 层（每层 +10 HP）。
        -- 旧存档里可能还留着 6–10 层被动（每层 +5 HP），它们不在新的 levels 表里，
        -- 会和新的 1–5 层叠加导致 HP 偏高，这里把它们摘掉。
        for i = 6, 10 do
            local id = "SCR_PB_12_" .. i
            local okP, has = pcall(Osi.HasPassive, g, id)
            if okP and tonumber(has) == 1 then
                pcall(Osi.RemovePassive, g, id)
                log("cleanup legacy toughness " .. id .. " -> " .. tostring(g):sub(1, 8))
            end
        end
    end
end

function SC.IronStacks.Install()
    if SC.IronStacks.installed then return end
    SC.IronStacks.installed = true
    Ext.Timer.WaitFor(3000, cleanup)
    log("install (cleanup-only)")
end

return SC.IronStacks
