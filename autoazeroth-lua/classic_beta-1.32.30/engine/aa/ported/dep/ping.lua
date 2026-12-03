-- PORTED TO AA -- aa/ported/dep/ping.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/ping.lua.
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

local ClearTarget = AA.protected.ClearTarget
local TargetLastTarget = AA.protected.TargetLastTarget

local lastPings = {}
local lastGlobalPing = 0
local GLOBAL_PING_COOLDOWN = 0.5
local PING_COOLDOWN = 2

local function ping(unit, type)
    if not unit or not unit.exists then
        return
    end

    local ref = unit.ref
    if not ref then
        return
    end

    local guid = unit.guid
    if not guid then
        return
    end

    local now = AA.time

    if now - lastGlobalPing < GLOBAL_PING_COOLDOWN then
        return
    end

    if lastPings[guid] and (now - lastPings[guid] < PING_COOLDOWN) then
        return
    end

    lastGlobalPing = now
    lastPings[guid] = now

    if unit.ref ~= 'target' then
        ClearTarget()
        unit.setTarget()
    end

    AA.protected.SendMacroPing(type, 'target')
    TargetLastTarget()
end

AA.PingAttack = function(unit)
    ping(unit, 0)
end

AA.PingWarning = function(unit)
    ping(unit, 1)
end

AA.PingAssist = function(unit)
    ping(unit, 2)
end

AA.PingOnMyWay = function(unit)
    ping(unit, 3)
end

AA.PingAlertThreat = function(unit)
    ping(unit, 4)
end

AA.PingAlertNotThreat = function(unit)
    ping(unit, 5)
end
