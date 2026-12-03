-- PORTED TO AA -- aa/ported/evade/prediction.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/prediction.lua.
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
local ipairs = ipairs

local spellsToPredictionEvade = {
    [AA.id.class.PALADIN] = {
        {
            name = "Fists of Justice",
            id = 105593,
            range = 20,
            facing = true,
            targeted = true,
            cd = true,
            conditions = function(source, dest)
                if not AA.mop then
                    return
                end

                if not source.used(105593) then
                    return
                end

                if source.used(AA.id.spell.HAMMER_OF_JUSTICE) then
                    return
                end

                if not dest.healer
                        and AA.healer.exists then
                    return
                end

                return true
            end,
            dr = "stun",
        },
        {
            name = "Hammer of Justice",
            id = AA.id.spell.HAMMER_OF_JUSTICE,
            range = 10,
            facing = true,
            targeted = true,
            cd = true,
            conditions = function(source, dest)
                if source.used(105593) then
                    return
                end

                if not dest.healer
                        and AA.healer.exists then
                    return
                end

                return true
            end,
            dr = "stun",
        },
        {
            name = "Blinding Light",
            id = AA.id.spell.BLINDING_LIGHT,
            range = 10,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                if AA.mop then
                    return
                end

                if AA.player.class3 == AA.id.class.SHAMAN then
                    return
                end

                if not dest.healer then
                    return
                end

                if not source.used(AA.id.spell.BLINDING_LIGHT, 120) then
                    return
                end

                if not source.used(AA.id.spell.HAMMER_OF_JUSTICE, 30) then
                    return
                end

                return true
            end,
            dr = "fear",
        }
    },
    [AA.id.class.WARRIOR] = {
        {
            name = "Intimidating Shout",
            id = AA.id.spell.INTIMIDATING_SHOUT,
            range = 10,
            facing = true,
            targeted = true,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                if source.speed < 20 or not source.used({ 100, 6544 }, 3) then
                    if dest.attackers().melee > 0 then
                        if AA.bestHealingTarget.hpa < 90 and AA.bestHealingTarget.guid == dest.guid then
                            return
                        end

                        if not dest.healer then
                            return
                        end

                        if #AA.fgroup == 2 then
                            return
                        end
                    end
                end

                return true
            end,
            dr = "fear",
            type = "physical"
        }
    },
    [AA.id.class.ROGUE] = {
        {
            name = "Kidney Shot",
            id = AA.id.spell.KIDNEY_SHOT,
            range = 5,
            facing = true,
            targeted = true,
            cd = true,
            dr = "stun",
            type = "physical"
        },
        {
            name = "Cheap Shot",
            id = AA.id.spell.CHEAP_SHOT,
            range = 5,
            facing = true,
            dr = "stun",
            type = "physical",
            conditions = function(source, dest)
                if not source.used({
                    AA.id.spell.SHADOWSTEP,
                    AA.id.spell.GRAPPLING_HOOK,
                    AA.id.spell.VANISH
                }, 3)
                then
                    return
                end

                return true
            end
        },
        {
            name = "Blind",
            id = AA.id.spell.BLIND,
            range = 15,
            facing = true,
            targeted = true,
            bcc = true,
            cd = true,
            dr = AA.id.dr.DISORIENT,
            type = "physical",
            conditions = function(source, dest)
                if not dest.healer then
                    return
                end

                if dest.disorientDR ~= 1 then
                    return
                end

                if dest.fightingWithClass({ AA.id.class.MAGE,
                                            AA.id.class.WARLOCK,
                                            AA.id.class.EVOKER }) then
                    return
                end

                if dest.attackers().total > 0 then
                    return
                end

                if not AA.enemies.bursting()
                        and not AA.bht.stunned then
                    return
                end

                return true
            end
        },
        {
            name = "Gouge",
            id = AA.id.spell.GOUGE,
            range = 5,
            facing = true,
            targeted = true,
            bcc = true,
            cd = true,
            dr = AA.id.dr.INCAPACITATE,
            type = "physical",
            conditions = function(source, dest)
                if AA.mop then
                    return
                end

                if not dest.healer then
                    return
                end

                if dest.incapacitateDR ~= 1 then
                    return
                end

                if not dest.facing(source) then
                    return
                end

                if dest.fightingWithClass({ AA.id.class.MAGE, AA.id.class.HUNTER }) then
                    return
                end

                if dest.attackers().total > 0 then
                    return
                end

                return true
            end
        }
    },
    [AA.id.class.MAGE] = {
        {
            name = "Dragon's Breath",
            id = AA.id.spell.DRAGONS_BREATH,
            range = 8,
            facing = true,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                -- Skip prediction in as Dragon's Breath exists for Fire Mage only in MoP
                if AA.mop and (source.specID == 62 or source.specID == 64) then
                    return
                end

                if AA.player.class3 == AA.id.class.SHAMAN then
                    return
                end

                if not dest.healer then
                    return
                end

                if not source.used(AA.id.spell.BLINK, 2)
                        and not source.used(AA.id.spell.SHIMMER, 2) then
                    return
                end

                return true
            end,
            dr = "disorient",
        }
    },
    [AA.id.class.MONK] = {
        {
            name = "Leg Sweep",
            id = AA.id.spell.LEG_SWEEP,
            range = 8,
            cd = true,
            conditions = function(source)
                if AA.mop and source.healer then
                    return
                end

                if not source.used({
                    AA.id.spell.CLASH,
                    AA.id.spell.PARALYSIS,
                    AA.id.spell.ROLL,
                    AA.id.spell.CHI_TORPEDO,
                }, 3) then
                    return
                end

                return true
            end,
            dr = "stun",
            type = "physical"
        },
        {
            name = "Paralysis",
            id = AA.id.spell.PARALYSIS,
            range = 15,
            targeted = true,
            facing = true,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                if AA.mop and source.healer then
                    return
                end

                if dest.fightingWithClass({ AA.id.class.MAGE, AA.id.class.HUNTER }) then
                    return
                end

                if dest.incapacitateDR ~= 1 then
                    return
                end

                if source.cooldown(AA.id.spell.LEG_SWEEP) > 1 then
                    return
                end

                if not source.used({
                    AA.id.spell.CLASH,
                    AA.id.spell.PARALYSIS,
                    AA.id.spell.ROLL,
                    AA.id.spell.CHI_TORPEDO,
                }, 3) then
                    return
                end

                return true
            end,
            dr = AA.id.dr.INCAPACITATE,
            type = "physical"
        },
        {
            name = "Fists of Fury",
            id = AA.id.spell.FISTS_OF_FURY,
            range = 8,
            cast = true,
            conditions = function(source, dest)
                if not dest.healer then
                    return
                end

                if dest.immuneSlow then
                    return
                end

                if dest.immunePhysicalDamage then
                    return
                end

                if source.channelID ~= AA.id.spell.FISTS_OF_FURY then
                    return
                end

                return true
            end,
            type = "physical"
        },
    },
    [AA.id.class.PRIEST] = {
        {
            name = "Psychic Scream",
            id = AA.id.spell.PSYCHIC_SCREAM,
            range = 8,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                -- Spectral Guise check
                if AA.mop and not source.used(112833, 3) then
                    return
                end

                if source.buff(AA.id.spell.DISPERSION) then
                    return
                end

                if source.buff(215769) then
                    return
                end

                if not dest.healer then
                    return
                end

                return true
            end,
            dr = "fear",
        },
    },
    [AA.id.class.DEATH_KNIGHT] = {
        {
            name = "Blinding Sleet",
            id = AA.id.spell.BLINDING_SLEET,
            bcc = true,
            facing = true,
            cd = true,
            conditions = function(source, dest)
                -- This spell doesn't exist in MoP
                if AA.mop then
                    return
                end

                if not source.used(AA.id.spell.DEATH_GRIP, 3) then
                    return
                end

                if source.dist > 12 then
                    return
                end

                return true
            end,
            dr = "disorient"
        },
    },
    [AA.id.class.EVOKER] = {
        {
            name = "Deep Breath",
            id = AA.id.spell.DEEP_BREATH_BUFF,
            range = 12,
            cast = true,
            conditions = function(source)
                if source.buffUptime(AA.id.spell.DEEP_BREATH_BUFF) < 0.2 then
                    return
                end

                return true
            end,
            dr = "stun"
        },
        {
            name = "Deep Breath",
            id = AA.id.spell.DEEP_BREATH,
            range = 12,
            cast = true,
            conditions = function(source)
                if source.buffUptime(AA.id.spell.DEEP_BREATH) < 0.2 then
                    return
                end

                return true
            end,
            dr = "stun"
        },
        {
            name = "Breath of Eons",
            id = AA.id.spell.BREATH_OF_EONS,
            range = 12,
            cast = true,
            conditions = function(source)
                if source.buffUptime(AA.id.spell.BREATH_OF_EONS) < 0.2 then
                    return
                end

                return true
            end,
            dr = "stun"
        }
    },
    [AA.id.class.WARLOCK] = {
        {
            name = "Howl of Terror",
            id = AA.id.spell.HOWL_OF_TERROR,
            range = 10,
            bcc = true,
            cd = true,
            conditions = function(source, dest)
                if AA.mop then
                    return
                end

                if not dest.healer then
                    return
                end

                if not source.used(AA.id.spell.HOWL_OF_TERROR, 120) then
                    return
                end

                return true
            end,
            dr = AA.id.dr.FEAR,
        }
    },
}

local activeEvadeEvents = {}

local function processEvadePrediction(opts)
    if not AA.pvp then
        return
    end

    if not AA.arena and not AA.player.combat then
        return
    end

    local dests = AA.fgroup.filter(function(dest)
        if dest.guid == AA.player.guid then
            return true
        end

        if not opts.any then
            return
        end

        if not dest.exists
                or dest.dead
                or dest.dist > 40
        then
            return
        end

        return true
    end)

    dests.loop(function(dest)
        AA.enemies.loop(function(source)
            local spells = spellsToPredictionEvade[source.class3]
            if not spells then
                return
            end

            if not source.player
                    or source.dead
                    or source.ccRemains > AA.buffer
                    or source.dist > dest.range()
                    or not source.canAttack
                    or not source.los then
                return
            end

            if dest.guid == AA.player.guid and source.class3 == AA.id.class.ROGUE then
                if source.used(AA.id.spell.SHADOWSTEP, AA.delays.human.now) then
                    return
                end
            end

            for _, config in ipairs(spells) do
                local valid = true

                if config.dr
                        and dest.drImmune({ timeAhead = 0, dr = config.dr }) then
                    valid = false
                end

                if valid and not config.cast and (source.casting or source.channeling) then
                    valid = false
                end

                if valid and config.cd and source.cooldown(config.id) > 1 then
                    valid = false
                end

                if valid and config.conditions and not config.conditions(source, dest) then
                    valid = false
                end

                if valid and config.range then
                    local dist = config.targeted and source.dist or source.distLiteral
                    local range = config.range + 2

                    if config.dr == AA.id.dr.FEAR
                            and AA.player.class3 == AA.id.class.SHAMAN then
                        range = range + 5
                    end

                    if dist > range then
                        valid = false
                    end
                end

                if valid
                        and config.facing
                        and not source.facing(dest, 90) then
                    valid = false
                end

                if valid
                        and (not AA.arena or not dest.healer)
                        and config.targeted
                        and source.target.guid ~= dest.guid then
                    valid = false
                end

                if valid and config.bcc then
                    local attackers = dest.attackers()

                    if attackers.total >= 2 then
                        valid = false
                    end

                    if not AA.arena then
                        if attackers.melee > 1 then
                            valid = false
                        end
                    end
                end

                if valid then
                    local predictionEvent = {
                        startTime = AA.time,
                        evadeTime = AA.time,
                        endTime = AA.time + AA.spellCastBuffer,
                        spellID = config.id,
                        spellName = config.name,
                        enemy = source,
                        source = source,
                        dest = dest,
                        target = dest,
                        dr = config.dr,
                        config = config,
                    }
                    tinsert(activeEvadeEvents, predictionEvent)

                    AA.debug.evade("[EVADE PREDICTION] Detected: " .. config.name .. " on " .. dest.name)
                end
            end
        end)
    end)
end
local processEvadePredictionCached = AA.cch:new(5, processEvadePrediction, function(opts)
    return opts and opts.any and "any" or "player"
end)

AA.EvadePrediction = function(opts)
    opts = opts or {}
    local blacklist = opts.blacklist or {}
    processEvadePredictionCached(opts)

    if #activeEvadeEvents == 0 then
        return false
    end

    for i = #activeEvadeEvents, 1, -1 do
        local ev = activeEvadeEvents[i]
        local dest = ev.dest
        local type = ev.config and ev.config.type or "magic"

        if AA.time > ev.endTime then
            tremove(activeEvadeEvents, i)
        elseif ev.config.dr and dest.drImmune({ timeAhead = 0, dr = ev.config.dr }) then
            AA.debug.evade("[EVADE PREDICTION] Removed " .. ev.spellName .. " on " .. dest.name .. " - gained immunity")
            tremove(activeEvadeEvents, i)
        elseif type == "magic" and dest.magicEffectImmunityRemains > 1 then
            AA.debug.evade("[EVADE PREDICTION] Removed " .. ev.spellName .. " on " .. dest.name .. " - gained magic immunity")
            tremove(activeEvadeEvents, i)
        elseif type == "physical" and dest.physicalEffectImmunityRemains > 1 then
            AA.debug.evade("[EVADE PREDICTION] Removed " .. ev.spellName .. " on " .. dest.name .. " - gained physical immunity")
            tremove(activeEvadeEvents, i)
        end
    end

    if #activeEvadeEvents == 0 then
        return false
    end

    local relevantEvents = {}
    for _, ev in ipairs(activeEvadeEvents) do
        local isBlacklisted = false
        for __2, blacklistedID in ipairs(blacklist) do
            if ev.spellID == blacklistedID then
                isBlacklisted = true
                break
            end
        end

        if not isBlacklisted and (ev.dest.guid == AA.player.guid or opts.any) then
            tinsert(relevantEvents, ev)
        elseif isBlacklisted then
            AA.debug.evade("[EVADE PREDICTION] Skipped " .. ev.spellName .. ", blacklisted spell ID.")
        end
    end

    if #relevantEvents == 0 then
        return false
    end

    return relevantEvents
end
