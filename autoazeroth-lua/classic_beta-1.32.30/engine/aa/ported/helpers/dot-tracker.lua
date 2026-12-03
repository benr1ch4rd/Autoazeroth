-- PORTED TO AA -- aa/ported/helpers/dot-tracker.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/dot-tracker.lua.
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

local dottedUnits = {}
local DOT_TIMEOUT = 2

AA.onEvent(function(eventInfo, subevent, source, dest)
    if subevent ~= "SPELL_PERIODIC_DAMAGE" then
        return
    end

    if not source or not dest then
        return
    end

    local destGUID = dest.guid
    if not destGUID then
        return
    end

    dottedUnits[destGUID] = AA.time
end)

local isDotted = function(unit)
    if not unit or not unit.exists then
        return false
    end

    local lastTick = dottedUnits[unit.guid]
    if lastTick and (AA.time - lastTick) <= DOT_TIMEOUT then
        return true
    end

    if unit.debuffDescriptions then
        for _, description in ipairs(unit.debuffDescriptions) do
            if description:match("sec%.") or description:match("seconds%.") then
                return true
            end
        end
    end

    return false
end
AA.addObjectAttribute("dotted", isDotted)

AA.onTick(function()
    for guid, lastTick in pairs(dottedUnits) do
        if (AA.time - lastTick) > DOT_TIMEOUT then
            dottedUnits[guid] = nil
        end
    end
end, { interval = 5 })