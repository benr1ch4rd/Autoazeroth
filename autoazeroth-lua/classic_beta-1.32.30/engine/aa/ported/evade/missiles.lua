-- PORTED TO AA -- aa/ported/evade/missiles.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/missiles.lua.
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

local tinsert = table.insert
local tremove = table.remove
local max = math.max

local freezingTrapConfig = {
    name = "Freezing Trap",
    dr = AA.id.dr.INCAPACITATE,
}

local missilesToEvade = {
    [AA.id.spell.FREEZING_TRAP] = freezingTrapConfig,
    [AA.id.spell.FREEZING_TRAP_MOP] = freezingTrapConfig,
    [AA.id.spell.FREEZING_TRAP_MOP_LAUNCHER] = freezingTrapConfig,
}

local missileDetected = 0
local activeMissileEvents = {}

local function processMissileEvade(opts)
    if not AA.pvp then
        return
    end

    if AA.time - missileDetected > 2 then
        return
    end

    local dests = AA.fgroup.filter(function(dest)
        if AA.player.isUnit(dest) then
            return true
        end

        if not opts or not opts.any then
            return
        end

        if not dest.exists or dest.dead then
            return
        end

        if dest.dist > AA.player.range() then
            return
        end

        return true
    end)

    AA.missiles.track(function(missile)
        local config = missilesToEvade[missile.spellId]
        if not config then
            return
        end

        local creator = missile.source
        if not creator or creator.friend then
            return
        end

        dests.loop(function(dest)
            if not dest.exists then
                return
            end

            if dest.distanceTo(missile.hx, missile.hy, missile.hz) <= 12 then
                local missileEvent = {
                    startTime = AA.time,
                    endTime = AA.time + AA.spellCastBuffer,
                    evadeTime = AA.time - AA.spellCastBuffer,
                    spellID = missile.spellId,
                    spellName = config.name,
                    source = creator,
                    enemy = creator,
                    dest = dest,
                    target = dest,
                }
                tinsert(activeMissileEvents, missileEvent)

                AA.debug.evade("[EVADE MISSILES] Detected missiles track: " .. config.name .. " on " .. dest.name)
            end
        end)
    end)
end

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_SUCCESS" then
        local spellID = select(12, unpack(info))
        local config = missilesToEvade[spellID]

        if not config then
            return
        end

        if not source or not source.exists then
            return
        end

        if not source.enemy then
            return
        end

        local dest_2 = AA.player
        if AA.arena and not AA.player.healer and AA.healer.exists then
            dest_2 = AA.healer
        end

        if not dest_2.exists then
            return
        end

        local dist = source.distanceTo(dest_2)
        missileDetected = AA.time

        if dist > 40 then
            return
        end

        local ev = {
            startTime = AA.time,
            endTime = AA.time + AA.spellCastBuffer,
            evadeTime = AA.time - AA.spellCastBuffer,
            spellID = spellID,
            spellName = config.name,
            source = source,
            enemy = source,
            dest = dest_2,
            target = dest_2,
        }

        if dist > 12 then
            local projectileSpeed = 20.5
            local travelTime = dist / projectileSpeed

            ev.endTime = AA.time + travelTime
            ev.evadeTime = ev.endTime - AA.spellCastBuffer
        end

        tinsert(activeMissileEvents, ev)
        AA.debug.evade("[EVADE MISSILES] Detected event: " .. config.name)
    end
end)

AA.EvadeMissiles = function(opts)
    opts = opts or {}

    processMissileEvade(opts)

    if #activeMissileEvents == 0 then
        return false
    end

    for i = #activeMissileEvents, 1, -1 do
        local ev = activeMissileEvents[i]
        local dest = ev.dest or AA.player
        local cfg = missilesToEvade[ev.spellID]

        if not cfg then
            tremove(activeMissileEvents, i)
        elseif not dest or not dest.exists then
            AA.debug.evade("[EVADE MISSILES] Removed " .. (ev.spellName or "event") .. " - destination missing")
            tremove(activeMissileEvents, i)
        elseif ev.source and not ev.source.exists then
            AA.debug.evade("[EVADE MISSILES] Removed " .. (ev.spellName or "event") .. " - source missing")
            tremove(activeMissileEvents, i)
        elseif AA.time > ev.endTime then
            tremove(activeMissileEvents, i)
        elseif dest.drImmune({ timeAhead = ev.endTime - AA.time, dr = cfg.dr }) then
            AA.debug.evade("[EVADE MISSILES] Removed " .. ev.spellName .. " on " .. (dest.name or "player") .. " - gained immunity")
            tremove(activeMissileEvents, i)
        elseif dest.magicEffectImmunityRemains > (ev.endTime - AA.time) then
            AA.debug.evade("[EVADE MISSILES] Removed " .. ev.spellName .. " on " .. (dest.name or "player") .. " - gained magic immunity")
            tremove(activeMissileEvents, i)
        elseif dest.debuff(AA.id.spell.FREEZING_TRAP_DEBUFF) then
            AA.debug.evade("[EVADE MISSILES] Removed " .. ev.spellName .. " on " .. (dest.name or "player") .. " - already trapped")
            tremove(activeMissileEvents, i)
        end
    end

    if #activeMissileEvents == 0 then
        return false
    end

    local relevantEvents = {}
    for _, ev in ipairs(activeMissileEvents) do
        local dest = ev.dest or AA.player
        if AA.player.isUnit(dest) or opts.any then
            tinsert(relevantEvents, ev)
        end
    end

    if #relevantEvents == 0 then
        return false
    end

    return relevantEvents
end
