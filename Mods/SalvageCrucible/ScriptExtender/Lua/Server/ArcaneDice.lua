-- 奥术掌控（#2）· 首次伤害附加 (M d N)/2（脚本部分）
--
-- 设计：每次施法对每个目标结算 1 次 —— 该目标首次伤害额外附加该法术主伤害骰的一半
--       （先掷 M d N 再减半向下取整；固定加值不计；仅 1 环以上伤害法术；只对角色）。
-- 实现：
--   * DealDamage 事件里取 Hit.SpellId（法术名）、Hit.SpellLevel（环位）、
--     Target、Caster、StoryActionId（每次施法唯一）。
--   * 查表 Shared/Data/SpellDice.lua（t292_gen_spell_dice.py 生成）拿该法术的伤害骰，
--     按实际环位补足后，给目标挂一条"伤害载体状态"（SCR_AD_<骰型>_<类型>），
--     其 OnApplyFunctors 执行 DealDamage((M d N)/2, 类型) 并自我移除 —— 掷骰、减半、
--     伤害类型、战斗记录显示全部由引擎正常管线完成。
--   * 防重复/防连环：同一 (StoryActionId, 目标) 只结算一次；载体状态造成的伤害没有法术名，
--     因此不会被本模块或 #3 元素掌控再次触发。
SC = SC or {}
SC.ArcaneDice = SC.ArcaneDice or {}

local TABLE = Ext.Require("Shared/Data/SpellDice.lua")

SC.ArcaneDice.seen = SC.ArcaneDice.seen or {}
SC.ArcaneDice.count = 0
SC.ArcaneDice.applying = false

local function log(s)
    SC.Log("arcanedice: " .. s)
    SC.SaveLog()
end

-- "8d6" / "1d4" → 掷出总和
local function rollDice(expr)
    local n, sides = tostring(expr or ""):match("^(%d+)d(%d+)$")
    n, sides = tonumber(n), tonumber(sides)
    if not n or not sides or n <= 0 or sides <= 1 then return nil end
    local total = 0
    for _ = 1, n do total = total + math.random(sides) end
    return total, n, sides
end

local function uuidOf(entity)
    if not entity then return nil end
    local ok, u = pcall(function() return entity.Uuid and entity.Uuid.EntityUuid end)
    if ok and u then return u end
    return nil
end

-- 按实际环位补足骰型：
--   * 环位变体条目（fixed = true，如 Projectile_Fireball_5）骰数已写死 → 原样返回
--   * 基础条目且有每环增量（up）→ 基础骰 + (实际环位 - 基础环位) × 增量
--   * 其余（如魔法飞弹升环只加发射数）→ 原样返回
local function diceForLevel(info, level)
    if info.fixed or not info.up then return info.dice end
    local n1, s1 = tostring(info.dice):match("^(%d+)d(%d+)$")
    local n2, s2 = tostring(info.up):match("^(%d+)d(%d+)$")
    if not n1 or not n2 or s1 ~= s2 then return info.dice end
    local extra = level - (tonumber(info.lvl) or level)
    if extra <= 0 then return info.dice end
    return string.format("%dd%s", tonumber(n1) + extra * tonumber(n2), s1)
end

local function isCharacter(guid)
    local ok, v = pcall(Osi.IsCharacter, guid)
    return ok and tonumber(v) == 1
end

local function onDealDamage(e)
    if SC.ArcaneDice.applying then return end
    local hit = e.Hit
    if not hit then return end
    local spell, level
    pcall(function()
        spell = hit.SpellId
        level = hit.SpellLevel
    end)
    if type(spell) ~= "string" or spell == "" then return end
    local info = TABLE[spell]
    if not info then return end
    level = tonumber(level) or 0
    if level < 1 then return end                 -- 戏法无效（仅 1 环以上）
    local target = uuidOf(e.Target)
    local caster = uuidOf(e.Caster)
    if not target or not caster then return end
    -- 只对角色生效：物品/家具/地形不翻倍、也不挂载体状态（用户 2026-11-29 要求）
    if not isCharacter(target) then
        log("skip non-character spell=" .. tostring(spell) .. " target=" .. tostring(target):sub(1, 8))
        return
    end
    local story = tonumber(e.StoryActionId) or 0
    local key = tostring(story) .. ":" .. tostring(target)
    if SC.ArcaneDice.seen[key] then return end
    if SC.ArcaneDice.count > 400 then             -- 简单清理，避免无限增长
        SC.ArcaneDice.seen = {}
        SC.ArcaneDice.count = 0
    end
    SC.ArcaneDice.seen[key] = true
    SC.ArcaneDice.count = SC.ArcaneDice.count + 1

    -- 0.60.0：附加伤害改为 (M d N)/2 —— 单段法术总伤害 = M d N + (M d N)/2。
    -- 走正常伤害管线：给目标挂一条"伤害载体状态"，OnApplyFunctors 里是 DealDamage((<骰型>)/2,<类型>)，
    -- 掷骰与减半都由引擎完成，随后立刻移除自己（同原版 Divination_Damage_Fire 的写法）。
    local dice = diceForLevel(info, level)
    local carrier = "SCR_AD_" .. tostring(dice) .. "_" .. tostring(info.dtype)
    SC.ArcaneDice.applying = true
    local ok = pcall(Osi.ApplyStatus, target, carrier, 1)
    SC.ArcaneDice.applying = false
    if ok then
        log(string.format("half spell=%s lvl=%d dice=(%s)/2 type=%s target=%s via=%s",
            spell, level, tostring(dice), tostring(info.dtype),
            tostring(target):sub(1, 8), carrier))
        return
    end
    -- 载体状态不存在时退回直接扣血（自己掷骰后取半）
    local value = rollDice(dice)
    if not value then
        log("skip bad dice " .. tostring(spell) .. " dice=" .. tostring(dice))
        return
    end
    value = math.floor(value / 2)
    SC.ArcaneDice.applying = true
    local ok2 = pcall(Osi.ApplyDamage, target, value, info.dtype, caster)
    SC.ArcaneDice.applying = false
    log(string.format("half spell=%s lvl=%d dice=(%s)/2=%d type=%s target=%s carrier=fail fallback=%s",
        spell, level, tostring(dice), value, tostring(info.dtype),
        tostring(target):sub(1, 8), tostring(ok2)))
end

function SC.ArcaneDice.Install()
    if SC.ArcaneDice.installed then return end
    SC.ArcaneDice.installed = true
    local ok, err = pcall(function()
        Ext.Events.DealDamage:Subscribe(onDealDamage)
    end)
    log("install ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err)))
        .. " table=" .. tostring(#TABLE))
end

return SC.ArcaneDice
