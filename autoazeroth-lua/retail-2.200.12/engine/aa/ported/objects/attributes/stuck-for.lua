-- PORTED TO AA -- aa/ported/objects/attributes/stuck-for.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/stuck-for.lua.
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

local unitStates = {}

C_Timer.NewTicker(30, function()
    -- Clean up old unit states
    local currentTime = AA.time
    for guid, state in pairs(unitStates) do
        if currentTime - state.lastUpdateTime > 60 then
            unitStates[guid] = nil
        end
    end
end)

local stuckFor = function(unit, range)
    range = range or 5
    
    local guid = unit.guid
    if not guid then
        return 0
    end
    
    local lastX, lastY, lastZ = unit.position()
    if not lastX then
        return 0
    end
    
    local currentTime = AA.time
    local state = unitStates[guid]
    
    if not state then
        state = {
            lastX = lastX,
            lastY = lastY,
            lastZ = lastZ,
            lastStuckTime = currentTime,
            lastUpdateTime = currentTime,
            wasStuck = false
        }
        unitStates[guid] = state
        return 0
    end
    
    local dx = lastX - state.lastX
    local dy = lastY - state.lastY
    local dz = lastZ - state.lastZ
    local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
    
    state.lastUpdateTime = currentTime
    
    local isStuck = distance < range
    
    if isStuck then
        if not state.wasStuck then
            state.lastStuckTime = currentTime
            state.wasStuck = true
        end
        return currentTime - state.lastStuckTime
    else
        if state.wasStuck then
            state.wasStuck = false
        end
        state.lastX = lastX
        state.lastY = lastY
        state.lastZ = lastZ
        state.lastStuckTime = currentTime
        return 0
    end
end

AA.addObjectFunction("stuckFor", stuckFor)