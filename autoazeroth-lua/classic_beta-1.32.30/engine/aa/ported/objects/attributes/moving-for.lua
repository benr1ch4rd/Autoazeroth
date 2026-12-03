-- PORTED TO AA -- aa/ported/objects/attributes/moving-for.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/moving-for.lua.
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

local lastMovingEventTime = AA.time
local player = AA.player
local unitMovingStates = {}

local movingFor = function(unit)
    -- Use event-based tracking for player
    if unit.ref == "player" then
        if not player.moving then
            return 0
        end
        return AA.time - lastMovingEventTime
    end
    
    -- Use state tracking for all other units
    local guid = unit.guid
    if not guid then
        return 0
    end
    
    local state = unitMovingStates[guid]
    if not state then
        state = {
            lastMovingStartTime = AA.time,
            wasMoving = unit.moving
        }
        unitMovingStates[guid] = state
    end
    
    -- Unit is not moving
    if not unit.moving then
        if state.wasMoving then
            state.wasMoving = false
        end
        return 0
    end
    
    -- Unit started moving
    if not state.wasMoving then
        state.lastMovingStartTime = AA.time
        state.wasMoving = true
    end
    
    return AA.time - state.lastMovingStartTime
end

AA.onEvent(function()
    lastMovingEventTime = AA.time
end, "PLAYER_STARTED_MOVING")

AA.addObjectAttribute("movingFor", movingFor)