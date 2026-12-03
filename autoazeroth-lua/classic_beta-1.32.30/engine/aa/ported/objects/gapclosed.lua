-- PORTED TO AA -- aa/ported/objects/gapclosed.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/gapclosed.lua.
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

local tostring = tostring
local max = math.max

local gapclosers = {
    [AA.id.class.DEATH_KNIGHT] = {
        [AA.id.spell.DEATH_GRIP] = true,
    },

    [AA.id.class.DEMON_HUNTER] = {
        [AA.id.spell.THE_HUNT] = true,
        [AA.id.spell.FEL_RUSH] = true,
    },

    [AA.id.class.DRUID] = {
        [AA.id.spell.WILD_CHARGE] = true,
        [AA.id.spell.WILD_CHARGE_BEAR] = true,
        [AA.id.spell.WILD_CHARGE_CAT] = true,
        [AA.id.spell.WILD_CHARGE_TRAVEL] = true,
        [AA.id.spell.DISPLACER_BEAST] = true,
    },

    [AA.id.class.HUNTER] = {
        [AA.id.spell.HARPOON] = true,
    },

    [AA.id.class.MAGE] = {
        [AA.id.spell.BLINK] = true,
        [AA.id.spell.SHIMMER] = true,
    },

    [AA.id.class.MONK] = {
        [AA.id.spell.ROLL] = true,
        [AA.id.spell.CLASH] = true,
        [AA.id.spell.FLYING_SERPENT_KICK] = true,
    },

    [AA.id.class.PALADIN] = {
        AA.id.spell.DIVINE_STEED
    },

    [AA.id.class.ROGUE] = {
        [AA.id.spell.SHADOWSTEP] = true,
        [AA.id.spell.GRAPPLING_HOOK] = true
    },

    [AA.id.class.WARRIOR] = {
        [AA.id.spell.CHARGE] = true,
        [AA.id.spell.HEROIC_LEAP] = true
    },
}

local gapcloserAbilities = {
    [AA.id.class.DEATH_KNIGHT] = {
        AA.id.spell.DEATH_GRIP,
    },

    [AA.id.class.DEMON_HUNTER] = {
        AA.id.spell.FEL_RUSH,
    },

    [AA.id.class.DRUID] = {
        {
            AA.id.spell.WILD_CHARGE,
            AA.id.spell.WILD_CHARGE_BEAR,
            AA.id.spell.WILD_CHARGE_CAT,
            AA.id.spell.WILD_CHARGE_TRAVEL,
            AA.id.spell.DISPLACER_BEAST,
        },
    },

    [AA.id.class.HUNTER] = {
        AA.id.spell.HARPOON
    },

    [AA.id.class.MAGE] = {
        AA.id.spell.BLINK,
        AA.id.spell.SHIMMER,
    },

    [AA.id.class.MONK] = {
        AA.id.spell.ROLL,
        AA.id.spell.CLASH,
        AA.id.spell.FLYING_SERPENT_KICK,
    },

    [AA.id.class.PALADIN] = {
        AA.id.spell.DIVINE_STEED
    },

    [AA.id.class.ROGUE] = {
        { AA.id.spell.SHADOWSTEP, AA.id.spell.GRAPPLING_HOOK }
    },

    [AA.id.class.WARRIOR] = {
        AA.id.spell.CHARGE,
        AA.id.spell.HEROIC_LEAP,
        AA.id.spell.INTERVENE,
    },
}

local gapclosed = function(unit, duration)
    if not unit or not unit.exists or not unit.player then
        return
    end

    duration = duration or 3
    local classGapclosers = gapclosers[unit.class3]
    if not classGapclosers then
        return
    end

    if unit.class3 == AA.id.class.MAGE and not AA.player.healer then
        return
    end

    for spellID, _ in pairs(classGapclosers) do
        local usedInfo = unit.used(spellID, duration)
        if usedInfo and usedInfo.timeAgo >= 1 then
            return true
        end
    end
end

local canGapclose = function(unit, timeAhead)
    if not unit or not unit.exists or not unit.player then
        return
    end

    timeAhead = timeAhead or 0
    local classAbilities = gapcloserAbilities[unit.class3]
    if not classAbilities then
        return
    end

    if unit.class3 == AA.id.class.MAGE and not AA.player.healer then
        return
    end

    for _, entry in ipairs(classAbilities) do
        if type(entry) == "table" then
            local maxCooldown = 0

            for __2, spellID in ipairs(entry) do
                local cd = unit.cooldown(spellID)
                maxCooldown = max(maxCooldown, cd)
            end

            if maxCooldown <= timeAhead then
                return true
            end
        else
            local spellID = entry
            local cd = unit.cooldown(spellID)
            if cd <= timeAhead then
                return true
            end
        end
    end
end

local gapclosedCache = AA.cch:new(3, gapclosed, function(unit, duration)
    local key = tostring(unit.guid)
    if duration then
        key = key .. "_" .. tostring(duration)
    end
    return key
end)

local canGapcloseCache = AA.cch:new(1, canGapclose, function(unit, timeAhead)
    local key = tostring(unit.guid)
    if timeAhead then
        key = key .. "_gap_" .. tostring(timeAhead)
    end
    return key
end)

AA.addObjectFunction("gapclosed", gapclosedCache)
AA.addObjectFunction("canGapclose", canGapcloseCache)