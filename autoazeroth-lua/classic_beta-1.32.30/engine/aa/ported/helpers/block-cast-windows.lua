-- PORTED TO AA -- aa/ported/helpers/block-cast-windows.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/block-cast-windows.lua.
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

local type = type
local ipairs = ipairs
local tinsert = table.insert
local tremove = table.remove

AA.castBlockingIntervals = AA.castBlockingIntervals or {}

AA.shouldNotMidCastAt = function(castMoment)
    AA.addCastBlockingInterval(castMoment - 0.1, castMoment + 0.1)
end

AA.removeShouldNotBeCastingAt = function(castMoment)
    AA.removeCastBlockingInterval(castMoment - 0.1, castMoment + 0.1)
end

AA.addCastBlockingInterval = function(startTime, endTime)
    if type(startTime) ~= "number" or type(endTime) ~= "number" then
        AA.printDev("Invalid interval parameters.")
        return
    end
    if startTime >= endTime then
        AA.printDev("Invalid blocking interval: startTime must be before endTime.")
        return
    end

    tinsert(AA.castBlockingIntervals, { start = startTime, finish = endTime })
    AA.debug.spell("Added blocking interval")
end

AA.removeCastBlockingInterval = function(startTime, endTime)
    for i = #AA.castBlockingIntervals, 1, -1 do
        local interval = AA.castBlockingIntervals[i]
        if interval.start == startTime and interval.finish == endTime then
            tremove(AA.castBlockingIntervals, i)
            AA.debug.spell("Removed blocking interval")
        end
    end
end

AA.clearAllCastBlockingIntervals = function()
    AA.castBlockingIntervals = {}
    AA.debug.spell("Cleared all blocking intervals.")
end

local function pruneCastBlockingIntervals()
    local now = AA.time
    for i = #AA.castBlockingIntervals, 1, -1 do
        if AA.castBlockingIntervals[i].finish <= now then
            tremove(AA.castBlockingIntervals, i)
        end
    end
end

AA.canCastFinishAt = function(finishTime)
    pruneCastBlockingIntervals()
    for _, interval in ipairs(AA.castBlockingIntervals) do
        if finishTime >= interval.start and finishTime <= interval.finish then
            return false
        end
    end
    return true
end
