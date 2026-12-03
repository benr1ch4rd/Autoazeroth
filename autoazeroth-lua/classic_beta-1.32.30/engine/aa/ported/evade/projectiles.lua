-- PORTED TO AA -- aa/ported/evade/projectiles.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/projectiles.lua.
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

local projectilesToEvade = {
    -- DAMAGE?
    [AA.id.spell.CONVOKE_THE_SPIRITS] = {
        prio = 1
    },
    -- Ray of Frost is not dodgeable by feign death and fade
    [AA.id.spell.RAY_OF_FROST] = {
        meld = true,
        prio = 1,
        condition = function()
            if AA.player.raceID == AA.id.race.NIGHT_ELF and AA.Shadowmeld:Castable() then
                return true
            end

            return false
        end
    },

    -- MELD
    [AA.id.spell.MORTAL_COIL] = {
        meld = true,
        prio = 3,
        dr = AA.id.dr.INCAPACITATE,
        condition = function()
            if AA.player.cooldowns().total > 0 then
                return true
            end

            if AA.player.healer
                    and (AA.bestHealingTarget.hpa < 70 or AA.enemies.bursting()) then
                return true
            end

            return false
        end
    },
    [AA.id.spell.THE_HUNT] = {
        meld = true,
        prio = 3,
        dr = AA.id.dr.STUN,
        successOnly = true,
        skipHumanization = true,
    },
    [AA.id.spell.STORM_BOLT] = {
        meld = true,
        prio = 3,
        dr = AA.id.dr.STUN,
        short = true,
        condition = function(dest)
            if AA.player.cooldowns().total > 0 then
                return true
            end

            if AA.player.healer
                    and (AA.bestHealingTarget.hpa < 70 or AA.enemies.bursting()) then
                return true
            end

            return false
        end
    },
    [19503] = { -- Scatter Shot
        meld = true,
        prio = 3,
        dr = AA.id.dr.DISORIENT,
        condition = function()
            return true
        end
    },
    [19386] = { -- Wyvern Sting
        meld = true,
        prio = 3,
        dr = AA.id.dr.INCAPACITATE,
        condition = function()
            return true
        end
    },
}

local activeEvadeEvents = {}

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_SUCCESS" or event == "SPELL_CAST_START" then
        if not source.enemy then
            return
        end

        local spellID, spellName = select(12, unpack(info))

        if dest.guid ~= AA.player.guid and not (source.target and source.target.guid == AA.player.guid) then
            return
        end

        local projectile = projectilesToEvade[spellID]
        if not projectile then
            return
        end

        if projectile.successOnly and event == "SPELL_CAST_START" then
            return
        end

        if projectile.dr and AA.player.drImmune({ timeAhead = 1, dr = projectile.dr, short = projectile.short }) then
            return
        end

        if projectile.condition and not projectile.condition(dest) then
            return
        end

        local delay = projectile.delay or 0
        local humanDelay = projectile.skipHumanization and 0 or AA.delays.human.now
        local evadeTime = AA.time + humanDelay + delay
        AA.shouldNotMidCastAt(evadeTime)

        local evadeEvent = {
            startTime = AA.time,
            evadeTime = evadeTime,
            endTime = evadeTime + AA.spellCastBuffer,
            prio = projectile.prio,
            enemy = source,
            source = source,
            spellID = spellID,
            spellName = spellName,
            dr = projectile.dr,
            short = projectile.short,
            meld = projectile.meld
        }
        tinsert(activeEvadeEvents, evadeEvent)

        AA.debug.evade("[EVADE PROJECTILE] Detected: " .. tostring(spellName))
    end
end)

AA.EvadeProjectiles = function()
    if #activeEvadeEvents == 0 then
        return false
    end

    for i = #activeEvadeEvents, 1, -1 do
        local ev = activeEvadeEvents[i]
        local enemy = ev.enemy
        if AA.time > ev.endTime then
            tremove(activeEvadeEvents, i)
        elseif not enemy or not enemy.exists then
            AA.debug.evade("[EVADE PROJECTILE] Removed " .. ev.spellName .. ", enemy nil/doesn't exist.")
            tremove(activeEvadeEvents, i)
        elseif ev.dr and AA.player.drImmune({ timeAhead = ev.endTime - AA.time, dr = ev.dr, short = ev.short }) then
            AA.debug.evade("[EVADE PROJECTILE] Removed " .. ev.spellName .. " - gained immunity")
            tremove(activeEvadeEvents, i)
        elseif AA.player.magicEffectImmunityRemains > (ev.endTime - AA.time) then
            AA.debug.evade("[EVADE PROJECTILE] Removed " .. ev.spellName .. " - gained magic immunity")
            tremove(activeEvadeEvents, i)
        end
    end

    if #activeEvadeEvents == 0 then
        return false
    end

    return activeEvadeEvents
end
