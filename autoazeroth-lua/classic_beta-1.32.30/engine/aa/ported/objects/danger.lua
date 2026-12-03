-- PORTED TO AA -- aa/ported/objects/danger.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/danger.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local danger = function(unit)
    if AA.pve then
        if unit.hpa <= 40 then
            return true
        end

        return false
    end

    if AA.pvp and unit.hpa <= 70 then
        local list = unit.friend and AA.fgroup or AA.enemies
        local voidShiftUsed = list.find(function(friendOfUnit)
            return friendOfUnit.used(AA.id.spell.VOID_SHIFT, 3)
        end)

        if not voidShiftUsed then
            if unit.damageReceived(1) >= 40 then
                AA.debug.unit("[DANGER] " .. unit.name .. " received damage: 1s -> 40")
                return true
            end

            if unit.damageReceived(2) >= 70 then
                AA.debug.unit("[DANGER] " .. unit.name .. " received damage: 2s -> 70")
                return true
            end
        end
    end

    local attackers = unit.attackers()
    local defensives = unit.defensives()

    if defensives.best == 0  then
        if unit.hpa <= 15 then
            return true
        end

        if defensives.total <= 1
                and unit.hpa <= 30 then
            return true
        end

        if defensives.total == 0 and (attackers.cds > 0 or attackers.total >= 3) then
            if unit.hpa <= 50 then
                return true
            end

            if AA.player.specID == AA.id.spec.RESTORATION_DRUID then
                if unit.hpa <= 70 and unit.hots(3) < 2 then
                    return true
                end
            end
        end
    end

    return false
end
local dangerCache = AA.cch:new(3, danger)
AA.addObjectFunction("danger", dangerCache)
