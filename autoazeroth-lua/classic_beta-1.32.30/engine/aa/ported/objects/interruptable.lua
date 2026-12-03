-- PORTED TO AA -- aa/ported/objects/interruptable.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/interruptable.lua.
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
local tostring = tostring
local math_floor = math.floor
local table_concat = table.concat

local warlockPets = {
    [AA.id.npc.OBSERVER_MOP] = AA.id.spell.OPTICAL_BLAST,
    [AA.id.npc.FELHUNTER] = AA.id.spell.SPELL_LOCK
}

local interrupts = {
    [AA.id.spec.BLOOD] = { range = 15, id = AA.id.spell.MIND_FREEZE, effect = "physical" },
    [AA.id.spec.FROST_DK] = { range = 15, id = AA.id.spell.MIND_FREEZE, effect = "physical" },
    [AA.id.spec.UNHOLY] = { range = 15, id = AA.id.spell.MIND_FREEZE, effect = "physical" },

    [AA.id.spec.HAVOC] = { range = 10, id = AA.id.spell.DISRUPT, effect = "physical" },
    [AA.id.spec.VENGEANCE] = { range = 10, id = AA.id.spell.DISRUPT, effect = "physical" },
    [AA.id.spec.DEVOURER] = { range = 10, id = AA.id.spell.DISRUPT, effect = "physical" },

    [AA.id.spec.BALANCE] = { range = 40, id = AA.id.spell.SOLAR_BEAM_SPELL, effect = "magic", condition = function(interrupter, unit)
        return unit.specID == AA.id.spec.RESTORATION_DRUID
    end },
    [AA.id.spec.FERAL] = { range = 13, id = AA.id.spell.SKULL_BASH, effect = "physical" },
    [AA.id.spec.GUARDIAN] = { range = 13, id = AA.id.spell.SKULL_BASH, effect = "physical" },
    [AA.id.spec.RESTORATION_DRUID] = nil,

    [AA.id.spec.DEVASTATION] = { range = 25, id = AA.id.spell.QUELL, effect = "physical" },
    [AA.id.spec.AUGMENTATION] = { range = 25, id = AA.id.spell.QUELL, effect = "physical" },

    [AA.id.spec.BEAST_MASTERY] = { range = 40, id = AA.id.spell.COUNTER_SHOT, effect = "physical" },
    [AA.id.spec.MARKSMANSHIP] = { range = 40, id = AA.id.spell.COUNTER_SHOT, effect = "physical" },
    [AA.id.spec.SURVIVAL] = { range = 5, id = AA.id.spell.MUZZLE, effect = "physical" },

    [AA.id.spec.ARCANE] = { range = 40, id = AA.id.spell.COUNTERSPELL, effect = "magic" },
    [AA.id.spec.FIRE] = { range = 40, id = AA.id.spell.COUNTERSPELL, effect = "magic" },
    [AA.id.spec.FROST_MAGE] = { range = 40, id = AA.id.spell.COUNTERSPELL, effect = "magic" },

    [AA.id.spec.BREWMASTER] = { range = 5, id = AA.id.spell.SPEAR_HAND_STRIKE, effect = "physical" },
    [AA.id.spec.WINDWALKER] = { range = 5, id = AA.id.spell.SPEAR_HAND_STRIKE, effect = "physical" },

    [AA.id.spec.PROTECTION_PALADIN] = { range = 5, id = AA.id.spell.REBUKE, effect = "physical" },
    [AA.id.spec.RETRIBUTION] = { range = 5, id = AA.id.spell.REBUKE, effect = "physical" },

    [AA.id.spec.ASSASSINATION] = { range = 5, id = AA.id.spell.KICK, effect = "physical" },
    [AA.id.spec.OUTLAW] = { range = 5, id = AA.id.spell.KICK, effect = "physical" },
    [AA.id.spec.SUBTLETY] = { range = 5, id = AA.id.spell.KICK, effect = "physical" },

    [AA.id.spec.ELEMENTAL] = { range = 30, id = AA.id.spell.WIND_SHEAR, effect = "magic" },
    [AA.id.spec.ENHANCEMENT] = { range = 30, id = AA.id.spell.WIND_SHEAR, effect = "magic" },
    [AA.id.spec.RESTORATION_SHAMAN] = { range = 30, id = AA.id.spell.WIND_SHEAR, effect = "magic" },

    [AA.id.spec.AFFLICTION] = { range = 40, id = AA.id.spell.SPELL_LOCK, effect = "magic" },
    [AA.id.spec.DEMONOLOGY] = { range = 40, id = AA.id.spell.SPELL_LOCK, effect = "magic" },
    [AA.id.spec.DESTRUCTION] = { range = 40, id = AA.id.spell.SPELL_LOCK, effect = "magic" },

    [AA.id.spec.ARMS] = { range = 5, id = AA.id.spell.PUMMEL, effect = "physical" },
    [AA.id.spec.FURY] = { range = 5, id = AA.id.spell.PUMMEL, effect = "physical" },
    [AA.id.spec.PROTECTION_WARRIOR] = { range = 5, id = AA.id.spell.PUMMEL, effect = "physical" },
}

local function canInterrupt(interrupter, unit, options)
    local timeAhead = options and options.timeAhead or AA.gcd
    local extendedRange = options and options.extendedRange or 3

    if not interrupter
            or interrupter.dead
            or not interrupter.player
            or interrupter.ccRemains > timeAhead then
        return
    end

    if not AA.arena and not interrupter.target.isUnit(unit) then
        return
    end

    if not ((interrupter.class3 == AA.id.class.WARLOCK and not interrupter.buff(AA.id.spell.GRIMOIRE_OF_SACRIFICE_BUFF)))
            and not interrupter.predictLoSOf(unit, timeAhead) then
        return
    end

    local interrupt = interrupts[interrupter.specID]
    if not interrupt then
        return
    end

    local effectiveRange = interrupt.range + extendedRange
    local interruptID = interrupt.id
    local warlockUsesPet = false
    local petCanInterrupt = false
    local pets

    if interrupter.class3 == AA.id.class.WARLOCK then
        local sacrificeBuff = interrupter.buffFrom({
            AA.id.spell.GRIMOIRE_OF_SACRIFICE_BUFF,
            AA.id.spell.GRIMOIRE_OF_SACRIFICE_BUFF_2
        })

        if sacrificeBuff then
            interruptID = AA.id.spell.SPELL_LOCK_GRIMOIRE
        else
            warlockUsesPet = true
            pets = unit.friend and AA.enemyPets or AA.friendlyPets

            pets.loop(function(pet)
                if petCanInterrupt then
                    return
                end

                if not pet.creator or not pet.creator.exists or not pet.creator.isUnit(unit) then
                    return
                end

                local spellID = warlockPets[pet.id]
                if not spellID then
                    return
                end

                if pet.dead then
                    return
                end

                if pet.distanceTo(unit) > effectiveRange then
                    return
                end

                if not pet.predictLoSOf(unit, timeAhead) then
                    return
                end

                petCanInterrupt = true
                interruptID = spellID
            end)
        end
    end

    if not petCanInterrupt and interrupter.distanceTo(unit) > effectiveRange then
        return
    end

    if interrupter.cooldown(interruptID) > timeAhead then
        return
    end

    if warlockUsesPet and not petCanInterrupt then
        local count = pets.aroundPredict(unit, timeAhead, 40, function(pet)
            if not warlockPets[pet.id] then
                return
            end

            if pet.dead then
                return
            end

            if not pet.predictLoSOf(unit, timeAhead) then
                return
            end

            return true
        end)

        if count == 0 then
            return
        end
    end

    if interrupt.effect == "physical" then
        if unit.physicalEffectImmunityRemains > timeAhead then
            return
        end
    end

    if interrupt.effect == "magic" then
        if unit.magicEffectImmunityRemains > timeAhead then
            return
        end
    end

    if interrupt.condition and not interrupt.condition(interrupter, unit) then
        return
    end

    return true
end

local function interruptable(unit, timeAhead, options)
    if AA.pve then
        return false
    end

    if type(timeAhead) == "table" then
        options = timeAhead
        timeAhead = options.timeAhead
    end

    timeAhead = timeAhead or AA.gcd
    options = options or {}

    local timeCheck = AA.player.gcdRemains + timeAhead

    if unit.stealth then
        return false
    end

    if unit.interruptImmunityRemains > timeCheck then
        return false
    end

    local list = unit.friend and AA.enemies or AA.fgroup

    if options.targetedOnly then
        list = list.filter(function(player)
            return player.target and player.target.exists and player.target.isUnit(unit)
        end)
    end

    if options.interruptedBefore then
        if type(options.interruptedBefore) == "number" then
            list = list.filter(function(player)
                return player.hasInterruptedBefore(unit, options.interruptedBefore)
            end)
        else
            list = list.filter(function(player)
                return player.hasInterruptedBefore(unit)
            end)
        end
    end

    if options.meleeOnly then
        list = list.filter(function(player)
            return player.melee
        end)
    end

    local canInterruptPlayers = list.filter(function(player)
        return canInterrupt(player, unit, { timeAhead = timeAhead, extendedRange = options.extendedRange })
    end)

    return #canInterruptPlayers > 0 and canInterruptPlayers or false
end

local function interruptableCacheKey(unit, timeAhead, options)
    local parts = {}

    parts[#parts + 1] = tostring(unit.guid)

    if type(timeAhead) == "number" then
        local rounded = math_floor(timeAhead + 0.5)
        parts[#parts + 1] = "ta" .. rounded
    elseif type(timeAhead) == "table" then
        options = timeAhead
        timeAhead = nil
    end

    if options then
        if options.timeAhead then
            local rounded = math_floor(options.timeAhead + 0.5)
            parts[#parts + 1] = "ta" .. rounded
        end
        if options.extendedRange then
            parts[#parts + 1] = "er" .. options.extendedRange
        end
        if options.targetedOnly then
            parts[#parts + 1] = "to"
        end
        if options.meleeOnly then
            parts[#parts + 1] = "mo"
        end
        if options.interruptedBefore ~= nil then
            if type(options.interruptedBefore) == "number" then
                parts[#parts + 1] = "ib" .. options.interruptedBefore
            else
                parts[#parts + 1] = "ib_true"
            end
        end
    end

    return table_concat(parts, "_")
end

local interruptableCache = AA.cch:new(5, interruptable, interruptableCacheKey)
AA.addObjectFunction("interruptable", interruptableCache)
AA.addObjectFunction("interruptible", interruptableCache)

--AA.onTick(function()
--    AA.enemies.loop(function(enemy)
--        if enemy.class3 ~= AA.id.class.WARLOCK then
--            return
--        end
--
--        print("----")
--        print(enemy.name)
--        print(enemy.used(115781))
--        print(enemy.used(19647))
--        print(enemy.used(119910))
--        print(enemy.used(132409))
--        print("----")
--    end)
--end)
