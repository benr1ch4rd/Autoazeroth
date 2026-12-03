-- PORTED TO AA -- aa/ported/objects/attributes/time-targeting.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/time-targeting.lua.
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

local lastTargetGuid
local targetStartTime = AA.time

local timeTargeting = function(unit)
    if not unit.isUnit(AA.target) then
        return 0
    end
    
    local currentTarget = AA.target
    if not currentTarget or not currentTarget.exists then
        lastTargetGuid = nil
        return 0
    end
    
    local currentGuid = currentTarget.guid
    if currentGuid ~= lastTargetGuid then
        lastTargetGuid = currentGuid
        targetStartTime = AA.time
        return 0
    end
    
    return AA.time - targetStartTime
end

AA.onTick(function()
    local currentTarget = AA.target
    if not currentTarget or not currentTarget.exists then
        if lastTargetGuid then
            lastTargetGuid = nil
            targetStartTime = AA.time
        end
        return
    end
    
    local currentGuid = currentTarget.guid
    if currentGuid ~= lastTargetGuid then
        lastTargetGuid = currentGuid
        targetStartTime = AA.time
    end
end)

AA.addObjectAttribute("timeTargeting", timeTargeting)