-- 死亡抗拒（设计 §5.4 #14）：每长休一次，倒地时以 1 HP 站起。
-- 触发：Osiris StatusApplied 事件里的 DOWNED 状态（由 Init.lua 转进来）。

SC.Ward = SC.Ward or {}

local DOWNED = "DOWNED"

local function wardLevel(guid)
    local design = SC.DesignByIdx(14)
    local lv1 = design and design.levels and design.levels[1]
    if not lv1 then return 0 end
    local ok, v = pcall(Osi.HasPassive, guid, lv1.id)
    return (ok and tonumber(v) == 1) and 1 or 0
end

function SC.Ward.OnDowned(guid)
    guid = SC.NormCharId(guid)
    if not guid then return end
    if wardLevel(guid) <= 0 then return end
    if SC.Persist.WardUsed(guid) then
        SC.Log("ward: already used today")
        SC.SaveLog()
        return
    end

    local okHp = pcall(Osi.SetHitpoints, guid, 1)
    pcall(Osi.RemoveStatus, guid, DOWNED)
    if not okHp then
        SC.Log("ward: SetHitpoints failed")
        SC.SaveLog()
        return
    end
    -- 倒地会把行动点清零；手动站起来时必须补回来，否则实时模式下会一直"没动作"
    local okAp = pcall(Osi.AddActionPoints, guid, 1)
    local okBa = pcall(Osi.AddBonusActionPoints, guid, 1)
    SC.Persist.SetWardUsed(guid, true)
    SC.Log("ward: revived at 1 HP (" .. tostring(guid) .. ") addAction="
        .. tostring(okAp) .. " addBonus=" .. tostring(okBa))
    SC.SaveLog()
end

function SC.Ward.ResetDaily(guid)
    pcall(SC.Persist.SetWardUsed, guid, false)
end
