-- PORTED TO AA -- aa/ported/evade/triggers.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/triggers.lua.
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

local triggersToEvadeSpellIDs = {
    [AA.id.spell.SIGIL_OF_MISERY] = true,
    [AA.id.spell.RING_OF_FROST] = true,
    [AA.id.spell.FREEZING_TRAP] = true,
    [AA.id.spell.FREEZING_TRAP_MOP] = true,
    [AA.id.spell.FREEZING_TRAP_MOP_LAUNCHER] = true,
    [AA.id.spell.BINDING_SHOT] = true,
    [AA.id.spell.CAPACITOR_TOTEM] = true,
    [AA.id.spell.SONG_OF_CHI_JI] = true,
}

local triggersToEvade = {
    -- swd/fade
    [AA.id.trigger.SIGIL_OF_MISERY] = {
        name = "Sigil of Misery",
        spellID = AA.id.spell.SIGIL_OF_MISERY,
        radius = 8,
        avoid = true,
        prio = 1,
        bcc = true,
        delay = 1,
        dr = AA.id.dr.FEAR
    },
    [AA.id.trigger.RING_OF_FROST] = {
        name = "Ring of Frost",
        spellID = AA.id.spell.RING_OF_FROST,
        debuffID = AA.id.spell.RING_OF_FROST_DEBUFF,
        radius = 6.5,
        avoid = true,
        prio = 1,
        bcc = true,
        delay = 0,
        dr = AA.id.dr.POLY,
        ignoreAny = true
    },
    [AA.id.trigger.SONG_OF_CHI_JI] = {
        name = "Song of Chi'ji",
        spellID = AA.id.spell.SONG_OF_CHI_JI,
        debuffID = AA.id.spell.SONG_OF_CHI_JI,
        radius = 6,
        avoid = true,
        prio = 1,
        bcc = true,
        delay = 0,
        dr = AA.id.dr.POLY,
        ignoreAny = true
    },

    -- fade
    [AA.id.trigger.FREEZING_TRAP] = {
        name = "Freezing Trap",
        spellID = AA.id.spell.FREEZING_TRAP,
        radius = 3,
        avoid = true,
        prio = 2,
        delay = 0,
        dr = AA.id.dr.POLY,
        ignoreAny = true,
    },
    [AA.id.trigger.FREEZING_TRAP_MOP] = {
        name = "Freezing Trap",
        spellID = AA.id.spell.FREEZING_TRAP_MOP,
        radius = 3,
        avoid = true,
        prio = 2,
        delay = 0,
        dr = AA.id.dr.POLY,
        ignoreAny = true,
    },
    [AA.id.trigger.BINDING_SHOT] = {
        name = "Binding Shot",
        spellID = AA.id.spell.BINDING_SHOT,
        debuffID = AA.id.spell.BINDING_SHOT_STUN_DEBUFF,
        radius = 5,
        avoid = false,
        prio = 2,
        delay = 0,
        dr = AA.id.dr.STUN,
        ignoreAny = true,
        short = true,
    },
    [AA.id.trigger.CAPACITOR_TOTEM] = {
        name = "Capacitor Totem",
        spellID = AA.id.spell.CAPACITOR_TOTEM,
        radius = 8,
        avoid = true,
        prio = 2,
        delay = 2,
        dr = AA.id.dr.STUN,
        short = true,
    },
}

local movementStopped = false
local triggerDetected = 0

local activeEvadeEvents = {}

local function evadeTrigger(list, dest)
    if not list then
        return
    end

    list.loop(function(trigger)
        local cfg = triggersToEvade[trigger.id]

        if not cfg then
            return
        end

        if not trigger.exists then
            return
        end

        if cfg.ignoreAny and not AA.player.isUnit(dest) then
            return
        end

        if trigger.dist > dest.range() then
            return
        end

        if trigger.creator.friend then
            return
        end

        if cfg.debuffID
                and trigger.creator
                and trigger.creator.exists
                and dest.recentCC({ source = trigger.creator, spellID = cfg.debuffID }) then
            return
        end

        if cfg.dr and dest.drImmune({ timeAhead = cfg.delay, dr = cfg.dr, short = cfg.short }) then
            return
        end

        if not cfg.avoid then
            if not AA.player.isUnit(dest) then
                return
            end

            local currentDist = trigger.distLiteral
            local predictedDist = trigger.predictDistanceLiteral(AA.spellCastBuffer)

            if currentDist <= cfg.radius then
                if not movementStopped then
                    movementStopped = true
                    AA.controlMovement(1)
                    C_Timer.After(10, function()
                        movementStopped = false
                    end)
                end

                if predictedDist < cfg.radius - 1 or not AA.player.moving then
                    return
                end
            end

            if currentDist > cfg.radius + 1 then
                return
            end
        end

        if cfg.avoid
                and dest.predictDistanceLiteral(AA.spellCastBuffer, trigger) > cfg.radius + 1 then
            return
        end

        local evadeTime = AA.time
        if cfg.delay > 0 then
            local timeElapsed = trigger.uptime
            if cfg.spellID == AA.id.spell.CAPACITOR_TOTEM and trigger.castTimeComplete then
                timeElapsed = trigger.castTimeComplete
            end

            evadeTime = AA.time
                    + cfg.delay
                    - timeElapsed
                    - AA.buffer
                    - AA.spellCastBuffer

            if dest.guid == AA.player.guid then
                AA.shouldNotMidCastAt(evadeTime)
            end
        end

        local evadeEvent = {
            startTime = AA.time,
            evadeTime = evadeTime,
            endTime = evadeTime + AA.spellCastBuffer,
            prio = cfg.prio,
            spellID = cfg.spellID,
            spellName = cfg.name,

            -- extra
            config = cfg,
            trigger = trigger,
            source = trigger.creator,
            dest = dest,
            short = cfg.short,
        }
        tinsert(activeEvadeEvents, evadeEvent)

        AA.debug.evade("[EVADE TRIGGER] Detected: " .. cfg.name .. " on " .. dest.name)
    end)
end

local function checkMovedOutOfTrigger(ev)
    local cfg = ev.config
    local trigger = ev.trigger
    local dest = ev.dest

    if not cfg or not trigger or not dest then
        return false
    end

    if not trigger.exists or not dest.exists then
        return true
    end

    if cfg.avoid
            and (cfg.radius + 0.5 < dest.distanceToLiteral(trigger))
            and (cfg.radius + 2 < dest.predictDistanceLiteral(0.5, trigger)) then
        AA.debug.evade("[EVADE TRIGGER] " .. dest.name .. " moved out of the trigger radius for " .. cfg.name)
        return true
    end

    return false
end

local function processEvadeTrigger(opts)
    if not AA.pvp then
        return
    end

    if AA.time - triggerDetected > 10 then
        return
    end

    local dests = AA.fgroup.filter(function(dest)
        if AA.player.isUnit(dest) then
            return true
        end

        if not opts or not opts.any then
            return
        end

        if not dest.exists
                or dest.dead
                or dest.dist > AA.player.range() then
            return
        end

        return true
    end)

    dests.loop(function(dest)
        local everything = AA.triggers
                                .plus(AA.units)
                                .plus(AA.dynamicObjects)
        evadeTrigger(everything, dest)
    end)
end

local processEvadeTriggerCached = AA.cch:new(3, processEvadeTrigger, function(opts)
    return opts and opts.any and "any" or "player"
end)

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_SUCCESS" then
        local spellID = select(12, unpack(info))
        if source.enemy and triggersToEvadeSpellIDs[spellID] then
            triggerDetected = AA.time
        end
    end
end)

AA.EvadeTrigger = function(opts)
    processEvadeTriggerCached(opts)

    if #activeEvadeEvents == 0 then
        return false
    end

    for i = #activeEvadeEvents, 1, -1 do
        local ev = activeEvadeEvents[i]
        local dest = ev.dest
        local cfg = ev.config

        if not dest or not dest.exists then
            AA.debug.evade("[EVADE TRIGGER] Removed: " .. (cfg and cfg.name or "event") .. " - destination missing")
            tremove(activeEvadeEvents, i)
        elseif ev.trigger and not ev.trigger.exists then
            AA.debug.evade("[EVADE TRIGGER] Removed: " .. (cfg and cfg.name or "event") .. " - trigger missing")
            tremove(activeEvadeEvents, i)
        elseif AA.time > ev.endTime then
            tremove(activeEvadeEvents, i)
        elseif checkMovedOutOfTrigger(ev) then
            tremove(activeEvadeEvents, i)
        elseif cfg and cfg.dr and dest.drImmune({ timeAhead = ev.endTime - AA.time, dr = cfg.dr, short = cfg.short }) then
            AA.debug.evade("[EVADE TRIGGER] Removed: " .. cfg.name .. " on " .. (dest.name or "player") .. " - gained immunity")
            tremove(activeEvadeEvents, i)
        elseif dest.magicEffectImmunityRemains > (ev.endTime - AA.time) then
            AA.debug.evade("[EVADE TRIGGER] Removed: " .. (cfg and cfg.name or "event") .. " on " .. (dest.name or "player") .. " - gained magic immunity")
            tremove(activeEvadeEvents, i)
        end
    end

    if #activeEvadeEvents == 0 then
        return false
    end

    local relevantEvents = {}
    for _, ev in ipairs(activeEvadeEvents) do
        if ev.dest.guid == AA.player.guid or (opts and opts.any) then
            tinsert(relevantEvents, ev)
        end
    end

    if #relevantEvents == 0 then
        return false
    end

    return relevantEvents
end
