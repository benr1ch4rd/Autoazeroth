-- PORTED TO AA -- aa/ported/evade/collapsing-void.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/collapsing-void.lua.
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

local TRIGGER_ID = AA.id.trigger.COLLAPSING_VOID or 447445

local VOID_BLAST_SPELLS = {
    [AA.id.spell.VOID_BLAST] = true,
    [AA.id.spell.VOID_BLAST_2] = true,
}

local MIND_BLAST_SPELLS = {
    [AA.id.spell.MIND_BLAST] = true,
}

local BASE_DURATION = 8
local EXTENSION_PER_CAST = 1
local MAX_EXTENSIONS = 3
local RADIUS = 6

local min = math.min
local max = math.max
local unpack = unpack
local select = select
local pairs = pairs
local GetTime = GetTime

local tracked = {}
local pendingStartTimes = {}

local function buildInfo(data, now)
    local trigger = data.trigger
    if not trigger or not trigger.exists then
        return
    end

    local extensionsApplied = min(data.castCount or 0, MAX_EXTENSIONS)
    local totalDuration = BASE_DURATION + (extensionsApplied * EXTENSION_PER_CAST)
    local startTime = data.startTime or (now - (trigger.uptime or 0))
    local endTime = startTime + totalDuration

    return {
        trigger = trigger,
        startTime = startTime,
        endTime = endTime,
        totalDuration = totalDuration,
        castCount = data.castCount or 0,
        remains = max(0, endTime - now),
    }
end

AA.onEvent(function(info, event, source, dest)
    if event ~= "SPELL_CAST_SUCCESS" then
        return
    end

    local spellID = select(12, unpack(info))
    if MIND_BLAST_SPELLS[spellID] then
        local sourceGuid = source.guid
        local now = GetTime()
        pendingStartTimes[sourceGuid] = now
        for _, data in pairs(tracked) do
            if data.creatorGuid == sourceGuid then
                data.castCount = 0
                data.startTime = now
            end
        end
    elseif VOID_BLAST_SPELLS[spellID] then
        if source.specID ~= AA.id.spec.DISCIPLINE then
            return
        end

        for _, data in pairs(tracked) do
            if data.creatorGuid == source.guid then
                data.castCount = (data.castCount or 0) + 1
            end
        end
    end
end)

AA.EvadeCollapsingVoid = function()
    local now = GetTime()
    local results = {}
    local player = AA.player
    local bht = AA.bht

    if not AA.retail then
        return results
    end

    local list = AA.triggers
    list.loop(function(trigger)
        if trigger.id ~= TRIGGER_ID then
            return
        end

        local pointer = trigger.pointer
        local data = tracked[pointer]

        if not data then
            data = {
                castCount = 0,
            }
            tracked[pointer] = data
        end

        data.castCount = data.castCount or 0
        data.trigger = trigger

        local creatorGuid = trigger.creator.guid
        data.creatorGuid = creatorGuid

        local pendingStart = pendingStartTimes[creatorGuid]
        if pendingStart then
            data.startTime = pendingStart
            data.castCount = 0
            pendingStartTimes[creatorGuid] = nil
        end

        if not data.startTime then
            data.startTime = now - (trigger.uptime or 0)
        end

        local info = buildInfo(data, now)
        if info then
            local shouldAdd = true

            if not trigger.creator or not trigger.creator.enemy then
                shouldAdd = false
            end

            if shouldAdd
                    and trigger.dist <= RADIUS
                    and bht.hpa < 50
                    and player.hpa > 50
                    and trigger.distanceToLiteral(bht) <= RADIUS then
                shouldAdd = false
            end

            if shouldAdd
                    and player.magicDamageImmunityRemains > info.remains then
                shouldAdd = false
            end

            if shouldAdd then
                results[#results + 1] = info
            end
        end
    end)

    for pointer, data in pairs(tracked) do
        if data.trigger and not data.trigger.exists then
            tracked[pointer] = nil
        end
    end

    return results
end
