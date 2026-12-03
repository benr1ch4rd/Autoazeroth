-- PORTED TO AA -- aa/ported/objects/cp-on.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/cp-on.lua.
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

local cpOn = function(unit, target)
    if AA.retail then
        return unit.cp
    end

    if not unit.isUnit(AA.player) then
        return unit.cp
    end

    if not target or not target.exists then
        target = AA.target
    end

    if not target.enemy then
        return 0
    end

    return GetComboPoints(unit.pointer, target.pointer)
end
local cpOnCache = AA.cch:new(1, cpOn)
AA.addObjectFunction("cpOn", cpOnCache)
AA.addObjectFunction("comboPointsOn", cpOnCache)

local cpRange = function(unit, range)
    local enemy_2 = AA.enemies
                .within(range)
                .score(function(enemy)
        local score = 0
        score = score + AA.player.cpOn(enemy) * 100
        score = score + (100 - enemy.dist)
        return score
    end)

    if not enemy_2 or not enemy_2.exists then
        return 0, nil
    end

    return AA.player.cpOn(enemy_2), enemy_2
end
local cpRangeCache = AA.cch:new(1, cpRange)
AA.addObjectFunction("cpRange", cpRangeCache)
AA.addObjectFunction("comboPointsRange", cpRangeCache)
