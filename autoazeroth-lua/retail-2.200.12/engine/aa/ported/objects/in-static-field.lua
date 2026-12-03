-- PORTED TO AA -- aa/ported/objects/in-static-field.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/in-static-field.lua.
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

local unlocker, AA, ns = ...

local function inStaticField(unit, timeAhead)
    timeAhead = timeAhead or 0

    if not unit.fightingWithClass(AA.id.class.SHAMAN) then
        return
    end

    local foundEnemy = AA.enemies.find(function(enemy)
        if enemy.class3 ~= AA.id.class.SHAMAN then
            return
        end

        local used = enemy.used(AA.id.spell.STATIC_FIELD_TOTEM, 6)
        if not used then
            return
        end
        
        local timeRemaining = 6 - used.timeAgo - timeAhead
        return timeRemaining > 0
    end)

    if not foundEnemy then
        return
    end

    local foundStatic = AA.totems.find(function(totem)
        return totem.id == AA.id.npc.STATIC_FIELD_TOTEM and totem.distanceTo(unit) <= 8
    end)

    if not foundStatic then
        return
    end

    return true
end


local inStaticFieldCache = AA.cch:new(10, inStaticField, function(unit, timeAhead)
    local parts = { tostring(unit.guid) }
    
    if timeAhead then
        local rounded = math.floor(timeAhead + 0.5)  -- Round to nearest second
        parts[#parts + 1] = "ta" .. tostring(rounded)
    end
    
    return table.concat(parts, "_")
end)
AA.addObjectFunction("inStaticField", inStaticFieldCache)