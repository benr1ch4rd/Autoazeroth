-- PORTED TO AA -- aa/ported/evade/casting.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/casting.lua.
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

local evadeCastingSpells = {
    -- PvP
    ---- cc spells
    -- fade/meld only
    [AA.id.spell.CYCLONE] = { prio = 1, dr = AA.id.dr.CYCLONE },
    [AA.id.spell.MIND_CONTROL] = { prio = 1, dr = AA.id.dr.MC },

    [AA.id.spell.SHADOWFURY] = { prio = 1, dr = AA.id.dr.STUN, short = true },
    [AA.id.spell.SEARING_GLARE] = { prio = 1, range = 25 },
    [AA.id.spell.WAR_STOMP] = { prio = 1, range = 8, dr = AA.id.dr.STUN, short = true },

    -- death/fade/meld
    [AA.id.spell.MASS_POLYMORPH] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_1] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_2] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_3] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_4] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_5] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_6] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_7] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_8] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_9] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_10] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_11] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_12] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_13] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_14] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_15] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_16] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_17] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_1] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_2] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_3] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_4] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_5] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_6] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_7] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_8] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_9] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.REPENTANCE] = { prio = 2, bcc = true, dr = AA.id.dr.POLY },

    [AA.id.spell.SCARE_BEAST] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR_2] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR_3] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.TURN_EVIL] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.PSYCHIC_TERROR] = { prio = 2, bcc = true, dr = AA.id.dr.FEAR },

    [AA.id.spell.SLEEP_WALK] = { prio = 2, bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.SEDUCTION] = { prio = 2, bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.HIBERNATE] = { prio = 2, bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.MESMERIZE] = { prio = 2, bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.SONG_OF_CHI_JI] = { prio = 2, bcc = true, dr = AA.id.dr.DISORIENT, range = 8, facing = true },

    ---- dmg spells
    -- fade/meld only
    [AA.id.spell.CHAOS_BOLT] = { prio = 3 },
    [AA.id.spell.AIMED_SHOT] = { prio = 3 },
    [AA.id.spell.MINDGAMES] = { prio = 3 },
    [AA.id.spell.ARCANE_SURGE] = { prio = 3 },
    [AA.id.spell.COLLAPSING_STAR_CAST] = { prio = 3 },

    -- PvE
    -- meld only
    -- NERUBAR PALACE
    [AA.id.spell.BURROWING_CHARGE_NP] = { prio = 4 },

    -- ARA KARA
    [AA.id.spell.BURROWING_CHARGE_AK] = { prio = 4 },

    -- DAWNBREAKER
    [AA.id.spell.TORMENTING_RAY] = { prio = 4 },
    [AA.id.spell.TORMENTING_ERUPTION_1] = { prio = 4 },
    [AA.id.spell.TORMENTING_ERUPTION_2] = { prio = 4 },
    [AA.id.spell.TORMENTING_ERUPTION_3] = { prio = 4 },
    [AA.id.spell.TORMENTING_BEAM] = { prio = 4 },
    [AA.id.spell.ANIMATE_SHADOWS] = { prio = 4 },
    [AA.id.spell.BURSTING_COCOON] = { prio = 4 },
    [AA.id.spell.ABYSSAL_BLAST] = { prio = 4 },

    -- SIEGE OF BORALUS
    [AA.id.spell.AZERITE_CHARGE] = { prio = 4 },

    -- GRIM BATOL
    [AA.id.spell.ROCK_SPIKE] = { prio = 4 },
    [AA.id.spell.CORRUPT] = { prio = 4 },

    -- TWW S2
    -- MECHAGON
    [AA.id.spell.FOE_FLIPPER] = { prio = 4 },
    [AA.id.spell.MEGA_ZAP] = { prio = 4 },
    [AA.id.spell.EXPLOSIVE_LEAP_CAST] = { prio = 4 },

    -- MOTHERLODE
    [AA.id.spell.UPPERCUT] = { prio = 4 },
    [AA.id.spell.CHARGED_SHOT] = { prio = 4 },
    [AA.id.spell.MIND_LASH] = { prio = 4 },

    -- PRIORY
    [AA.id.spell.SAVAGE_MAULING] = { prio = 4 },
    [AA.id.spell.POUNCE_PRIORY] = { prio = 4 },
    [AA.id.spell.CINDERBLAST] = { prio = 4 },
    [AA.id.spell.FIREBALL_PRIORY_2] = { prio = 4 },
    [AA.id.spell.PURIFICATION] = { prio = 4 },

    -- CINDERBREW
    [AA.id.spell.ONE_HAND_HEADLOCK] = { prio = 4 },
    [AA.id.spell.BEE_ZOOKA] = { prio = 4 },
    [AA.id.spell.BOILING_FLAMES] = { prio = 4 },
    [AA.id.spell.BOILING_FLAMES_2] = { prio = 4 },
    [AA.id.spell.BOILING_FLAMES_3] = { prio = 4 },

    -- ROOKERY
    [AA.id.spell.ENERGIZED_BARRAGE] = { prio = 4 },

    -- TOP
    [AA.id.spell.BONE_SPEAR] = { prio = 4 },
}

local activeEvadeEvents = {}

local function processCastEvent(foundSpellID, foundSpellName, source, dest)
    if not source.enemy then
        return
    end

    local config = evadeCastingSpells[foundSpellID]
    if not config then
        return
    end

    local foundPrio = config.prio
    if foundPrio == 4
            and source.castTarget.guid ~= AA.player.guid then
        return
    end

    if source.castTarget.exists then
        dest = source.castTarget
    end

    if dest and dest.exists
            and dest.drImmune({
        timeAhead = source.castRemains,
        dr = config.dr,
        short = config.short,
        repentance = foundSpellID == AA.id.spell.REPENTANCE
    }) then
        return
    end

    local castRemains = source.castRemains
    if config.prio == 4 then
        castRemains = castRemains / 3
    end

    local evadeTime = AA.time + castRemains - AA.spellCastBuffer - AA.buffer

    local evadeEvent = {
        startTime = AA.time,
        evadeTime = evadeTime,
        endTime = evadeTime + AA.spellCastBuffer + AA.buffer,
        prio = foundPrio,
        enemy = source,
        source = source,
        spellID = foundSpellID,
        spellName = foundSpellName,
        config = config,
        dest = dest,
        target = dest,
    }
    tinsert(activeEvadeEvents, evadeEvent)

    AA.debug.evade("[EVADE CASTING] Detected: " .. foundSpellName .. "-" .. (dest.name or "no_target"))
end

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_START" then
        local foundSpellID, foundSpellName = select(12, unpack(info))
        AA.After(AA.tickRate, function()
            processCastEvent(foundSpellID, foundSpellName, source, dest)
        end)
    end
end)

AA.EvadeCasting = function(options)
    options = options or {}
    local blacklist = options.blacklist or {}

    if not activeEvadeEvents or #activeEvadeEvents == 0 then
        return false
    end

    local filteredEvents = {}

    for i = #activeEvadeEvents, 1, -1 do
        local evade = activeEvadeEvents[i]
        local enemy = evade.enemy
        local target = evade.target and evade.target.exists and evade.target or AA.player

        local isBlacklisted = false
        for _, blacklistedID in ipairs(blacklist) do
            if evade.spellID == blacklistedID then
                isBlacklisted = true
                break
            end
        end

        if AA.time > evade.endTime then
            tremove(activeEvadeEvents, i)
        elseif not enemy or not enemy.exists then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. ", enemy nil/doesn't exist.")
            tremove(activeEvadeEvents, i)
        elseif AA.time >= (evade.evadeTime - 0.1) and not enemy.losLiteral then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. ", enemy not in LoS.")
            tremove(activeEvadeEvents, i)
        elseif AA.time >= (evade.evadeTime - 0.1) and enemy.dist > (evade.config.range or 40) then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. ", enemy too far.")
            tremove(activeEvadeEvents, i)
        elseif evade.config.facing and not enemy.facing(AA.player) then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. ", enemy not facing us.")
            tremove(activeEvadeEvents, i)
        elseif not enemy.channel and not enemy.casting then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. ", enemy not casting anymore.")
            tremove(activeEvadeEvents, i)
        elseif target and target.drImmune({ timeAhead = evade.endTime - AA.time, dr = evade.config.dr, maxDR = options.maxDR, short = evade.config.short }) then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. " - target gained immunity")
            tremove(activeEvadeEvents, i)
        elseif target and target.exists and target.magicEffectImmunityRemains > (evade.endTime - AA.time) then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. " - target gained magic immunity")
            tremove(activeEvadeEvents, i)
        elseif evade.spellID == AA.id.spell.HIBERNATE and target and target.exists and not target.beast then
            AA.debug.evade("[EVADE CASTING] Removed " .. evade.spellName .. " - target is not beast anymore")
            tremove(activeEvadeEvents, i)
        else
            local noTargetButFacing = (not evade.target or not evade.target.exists) and enemy.playerFacing and enemy.dist < 40
            if not isBlacklisted and (options.any or noTargetButFacing or AA.player.isUnit(evade.target)) then
                tinsert(filteredEvents, evade)
            elseif isBlacklisted then
                AA.debug.evade("[EVADE CASTING] Skipped " .. evade.spellName .. ", blacklisted spell ID.")
            end
        end
    end

    if #filteredEvents == 0 then
        return false
    end

    return filteredEvents
end

local GetSpellInfo = AA.dep.GetSpellInfo

-- Stealth cast detection for Cyclone/Polymorph that don't trigger SPELL_CAST_START
AA.onTick(function()
    if not AA.arena then
        return
    end

    if AA.ArenaTime > 30 then
        return
    end

    if not AA.player.fightingWith({ AA.id.class.MAGE, AA.id.class.DRUID }) then
        return
    end

    AA.enemies.loop(function(enemy)
        local classID = enemy.class3
        if classID ~= AA.id.class.MAGE and classID ~= AA.id.class.DRUID then
            return
        end

        local castID = enemy.castID
        if not castID then
            return
        end

        local config = evadeCastingSpells[castID]
        if not config then
            return
        end

        for _, event in ipairs(activeEvadeEvents) do
            if event.enemy and event.enemy.guid == enemy.guid and event.spellID == castID then
                return
            end
        end

        local target = enemy.castTarget and enemy.castTarget.exists and enemy.castTarget or nil

        if target and target.drImmune({ timeAhead = enemy.castRemains - AA.buffer, dr = config.dr, short = config.short }) then
            return
        end

        local castRemains = enemy.castRemains
        local evadeTime = AA.time + castRemains - AA.spellCastBuffer - AA.buffer
        local spellName = GetSpellInfo(castID)

        local evadeEvent = {
            startTime = AA.time,
            evadeTime = evadeTime,
            endTime = evadeTime + AA.spellCastBuffer + AA.buffer,
            prio = config.prio,
            enemy = enemy,
            source = enemy,
            spellID = castID,
            spellName = "Stealth " .. spellName,
            config = config,
            dest = target,
            target = target,
            stealthCast = true,
        }

        tinsert(activeEvadeEvents, evadeEvent)
        AA.debug.evade("[EVADE CASTING] Detected stealth cast: " .. spellName .. " from " .. enemy.name)
    end)
end, true)
