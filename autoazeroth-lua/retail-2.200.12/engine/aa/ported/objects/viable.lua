-- PORTED TO AA -- aa/ported/objects/viable.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/viable.lua.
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

local viable = function(unit, options)
    options = options or {}

    if options.facing == nil then
        options.facing = true
    end

    if options.los == nil then
        if (AA.arena and unit.enemy) or not AA.arena then
            options.los = true
        end

        if AA.arena and unit.friend then
            options.los = false
        end
    end

    if not unit then
        return
    end

    if not unit.exists then
        return
    end

    if unit.dead then
        return
    end

    if not AA.arena and unit.dist > AA.player.range() then
        return
    end

    if options.los and not unit.los then
        return
    end

    if unit.friend and unit.immuneHealing then
       return
    end

    if unit.enemy then
        if options.melee and not unit.meleeRange then
            return
        end

        if options.los and not unit.los then
            return
        end

        if options.facing
                and not unit.playerFacing then
            return
        end

        if AA.pvp and AA.player.healer then
            if unit.bcc then
                return
            end

            local incoming = unit.incoming()
            if incoming.cc then
                return
            end
        end

        local damageType = AA.player.damageType
        if damageType == "physical" then
            if unit.immunePhysicalDamage then
                return
            end
        elseif damageType == "magic" then
            if unit.immuneMagicDamage then
                return
            end
        else
            if unit.immuneMagicDamage and unit.immunePhysicalDamage then
                return
            end
        end
    end

    return true
end

local viableCache = AA.cch:new(5, viable, function(unit, options)
    local key = (type(unit) == "table" and unit.guid) and unit.guid or tostring(unit)
    if options then
        local facing = options.facing == nil and "default" or tostring(options.facing)
        local los = options.los == nil and "default" or tostring(options.los)
        local melee = tostring(options.melee or "false")
        key = key .. "_f:" .. facing .. "_l:" .. los .. "_m:" .. melee
    end
    return key
end)
AA.addObjectFunction("viable", viableCache)

