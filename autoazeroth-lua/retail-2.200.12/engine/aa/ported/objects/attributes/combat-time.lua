-- PORTED TO AA -- aa/ported/objects/attributes/combat-time.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/combat-time.lua.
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

local lastCombatStartTime = AA.time
local player = AA.player
local unitCombatStates = {}

local combatTime = function(unit)
    if AA.arena then
        return AA.ArenaTime
    end

    -- Use event-based tracking for player
    if unit.ref == "player" then
        if not player.combat then
            return 0
        end
        return AA.time - lastCombatStartTime
    end
    
    -- Use state tracking for all other units
    local guid = unit.guid
    if not guid then
        return 0
    end
    
    local state = unitCombatStates[guid]
    if not state then
        state = {
            lastCombatStartTime = AA.time,
            wasInCombat = unit.combat
        }
        unitCombatStates[guid] = state
    end
    
    -- Unit is not in combat
    if not unit.combat then
        if state.wasInCombat then
            state.wasInCombat = false
        end
        return 0
    end
    
    -- Unit entered combat
    if not state.wasInCombat then
        state.lastCombatStartTime = AA.time
        state.wasInCombat = true
    end
    
    return AA.time - state.lastCombatStartTime
end

AA.onEvent(function()
    lastCombatStartTime = AA.time
end, "PLAYER_REGEN_DISABLED")

AA.addObjectAttribute("combatTime", combatTime)
