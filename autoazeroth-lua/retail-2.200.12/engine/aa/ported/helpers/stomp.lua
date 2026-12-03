-- PORTED TO AA -- aa/ported/helpers/stomp.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/stomp.lua.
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

local function stomp(spell, options)
    options = options or {}
    
    if not AA.Setting("misc_stomp_totems", false) then
        return
    end
    
    if not AA.arena and AA.pvp and not AA.Setting("misc_stomp_totems_bg", false) then
        return
    end
    
    local totemToStomp
    local baseDelay = AA.Setting("misc_stomp_uptime_delay", 0.6)
    local stompDelay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now
    local totemIDs = options.totemIDs or options.totemIds
    local excludeTotemIDs = options.excludeTotemIDs or options.excludeTotemIds

    AA.totems.stomp(function(totem, uptime)
        if uptime < stompDelay then
            return
        end

        -- Tremor Totem (5913): skip if no fear classes on friendly team
        if totem.id == 5913 then
            if not AA.alliedWithClass({ AA.id.class.PRIEST, AA.id.class.WARLOCK, AA.id.class.EVOKER, AA.id.class.WARRIOR }) then
                return
            end
        end

        -- Healing Tide Totem (59764): skip if <= 4 seconds remaining (lasts 10s total)
        if totem.id == 59764 and uptime >= 6 then
            return
        end

        -- Earthgrab Totem (60561) / Static Field Totem (179867): skip if no friendlies in range
        if totem.id == 60561 or totem.id == 179867 then
            if AA.fgroup.around(totem, 15) == 0 then
                return
            end
        end

        if totemIDs and not totemIDs[totem.id] then
            return
        end

        if excludeTotemIDs and excludeTotemIDs[totem.id] then
            return
        end

        if options.below and totem.health > options.below then
            return
        end

        if options.above and totem.health < options.above then
            return
        end

        if spell and not spell:Castable(totem) then
            return
        end

        if not totemToStomp or totem.health < totemToStomp.health then
            totemToStomp = totem
        end
    end)

    if not totemToStomp then
        return
    end

    return totemToStomp
end

AA.BestTotemToStomp = stomp
AA.Stomp = stomp